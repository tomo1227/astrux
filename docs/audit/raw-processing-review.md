# RAW 画像処理監査 (raw-processing-review.md)

> Astrux Scientific & Numerical Algorithm Audit — 監査フェーズの成果物。
> 本ドキュメントは解析と改善計画のみを含み、本番コードは変更していない。
> 推測と確認済み事実を明確に区別して記載する。

## 0. 監査対象コード

| ファイル | 役割 |
| --- | --- |
| `Astrux/StackImage.swift` | 画像読み込み。macOS: ImageIO 直接デコード (:75–88), iOS: CIRAWFilter→RGBA16 (:41–67) |
| `Astrux/StackImageExporter.swift` | エクスポート (TIFF/PSD/JPEG/HEIF, 8-bit 出力) |
| `Astrux/processing/LinearStackImage.swift` | 線形ワークスペースの Float16 RGBA 画像表現 |
| `Astrux/processing/StackPixelCombiner.swift:8` | `extendedLinearSRGB` ワークスペース定義 |
| `Astrux/processing/StarCentroid.swift` | 輝度重み計算 (線形 RGB) |

## 1. デコード経路の現状

### 1.1 macOS (StackImage.swift:75–88)

```swift
guard let source = ImportedImageSource.make(data: data, fileName: fileName),
    let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
else { return nil }
```

- `CGImageSourceCreateImageAtIndex` に **`options: nil`** を渡している (RAW-01)。
- ImageIO が RAW を受けたときの挙動: システムの RAW デコーダ (Apple ProRAW 相当の
  CoreImage デコードパス) が処理する。オプション未指定の場合、**トーンカーブ・
  ホワイトバランス・線形化の制御が一切できない**。
- 実際のパイプライン: RAW → (ImageIO 内部でデモザイク + トーン処理) → 8-bit sRGB 前提の
  CGImage ではなく `RGBAh` (Float16) に変換されてスタッキングへ渡される。
  **Float16 への変換は行われるが、その時点で線形光量かどうかはデコーダ次第**であり、
  アプリ側からは保証できない。

確認済み事実: `StackImage.swift:79` で options が nil であること。
推測 (確認が必要): ImageIO の RAW デコードがどのトーンカーブを適用するかは
macOS バージョン・カメラモデルに依存し、公開 API で一覧できない (RAW-02)。

### 1.2 iOS (StackImage.swift:41–67)

```swift
guard let filter = CIRAWFilter(imageData: data, identifierHint: type.identifier),
    let image = filter.outputImage, ...
    let rendered = rawContext.createCGImage(
        image, from: image.extent.integral, format: .RGBA16, colorSpace: image.colorSpace)
```

- `CIRAWFilter` を使用。プロパティ未設定のため、デフォルトの
  **ブース (gain/boost) とトーンカーブが適用された状態**で出力される可能性がある
  (RAW-02; Apple の CIRAWFilter はデフォルトでカメラ固有のブースを適用する)。
- 出力は `.RGBA16` (16-bit 整数 RGBA) で、線形性は `filter` の設定に依存する。

### 1.3 ワークスペース (確認済み, 良好)

- `StackPixelCombiner.colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)`
  (StackPixelCombiner.swift:8)。
- スタッキング中のピクセル形式は `.RGBAh` (Float16) (LinearStackImage.swift:27,
  StackPixelCombiner.swift:79, :233)。
- `StarCentroid` のレンダリングも `extendedLinearSRGB` + `.RGBAf` (StarCentroid.swift:5, :69)。

**評価**: スタッキング以降の計算は一貫して線形空間 + Float16 であり、
ガンマ変換が計算途中に入る経路はない。これは正当な設計 (RAW-03, 現状維持が適切)。

## 2. 発見事項

### RAW-01: macOS RAW デコードのオプション未指定

| 項目 | 内容 |
| --- | --- |
| 対象 | `StackImage.init?(data:fileName:)` (StackImage.swift:75–88) |
| 問題 | `CGImageSourceCreateImageAtIndex(source, 0, nil)` — デコードオプション未指定。線形化・トーンカーブ・ホワイトバランスの制御ができない |
| 根拠 | ImageIO の RAW デコードはデコーダ既定の処理を適用する。`kCGImageSourceDecodeToWideGamutRGB` / `kCGImageSourceDecodeToHDROutput` / `kCGImageSourceShouldCache` など指定可能なオプションがあり、未指定時のトーン処理は文書化されていない |
| 影響 | RAW から線形光量が得られている保証がなく、スタッキング (平均・クリッピング) が非線形データに対して行われる可能性。トーンカーブ適用済みデータへの sigma clipping は統計的前提 (加法性ノイズ・線形スケール) が崩れる |
| 改善案 | デコードオプションの明示 (`kCGImageSourceDecodeToHDROutput` 等) と、線形性の実機検証 ( black level ステップを撮った RAW でのデジタル数値の線形性確認) |
| 代替案 | iOS と同様に CIRAWFilter に統一し、`kCIInputAllowHighDynamicRangeKey` / boost 無効を明示設定する |
| 検証方法 | 露出を段階的に変えた同被写体 RAW の統計 (平均 vs 露出時間) が線形になるかを実測 |
| 優先度 | **High** |
| 確信度 | High (オプション未指定は確実) / Medium (実際の非線形性の程度は機種依存で追試が必要) |
| 分類 | 画質改善の余地がある (線形性の保証) |

### RAW-02: iOS CIRAWFilter のブース / トーン処理が未制御

| 項目 | 内容 |
| --- | --- |
| 対象 | `ImportedImageSource.decodeRaw` (StackImage.swift:41–54) |
| 問題 | `CIRAWFilter` のプロパティを一切設定していない。Apple のドキュメントはデフォルトでカメラ固有のブース (影子持ち上げ等) を適用すると記載する |
| 根拠 | CIRAWFilter の既定プロパティ (`boost`, `neutralChromaticity`, `toneCurve` 系) は non-linear な初期値を持つ |
| 影響 | iOS のみ RAW の見た目が「現像済み」状態になり、スタッキング統計の線形前提が崩れる。macOS との間で同一 RAW のスタッキング結果が一致しない |
| 改善案 | `filter.boost = 1.0` (または非適用) + 線形出力設定を明示 |
| 代替案 | macOS / iOS で同一の外部デコーダ戦略 (例: LibRaw バインド) — 依存追加のコストが大きい |
| 検証方法 | 同一 RAW を両 OS でデコードし、同一領域の統計比較 |
| 優先度 | **High** |
| 確信度 | High (未設定は確実) / Medium (デフォルトの非線形性の程度は OS バージョン依存で要確認) |
| 分類 | 画質改善の余地がある |

### RAW-03: 線形ワークスペース + Float16 スタッキング (良好)

| 項目 | 内容 |
| --- | --- |
| 対象 | `StackPixelCombiner.swift:8`, `LinearStackImage.swift:27` |
| 評価 | スタッキング・重心・統計はすべて `extendedLinearSRGB` + Float16 で行われ、途中にガンマ変換が入らない。正当な設計 |
| 残課題 | デコード段 (RAW-01/02) での線形性保証が前提条件 |
| 優先度 | — |
| 確信度 | High |
| 分類 | 現状維持が適切 |

### RAW-04: Float16 中間表現のダイナミックレンジ (F-04 関連)

| 項目 | 内容 |
| --- | --- |
| 対象 | `.RGBAh` ワークスペース (LinearStackImage.swift:27 等) |
| 問題 | Float16 は 1.0 以上では仮数部 10 ビット (≈3 桁)。線形光量で白飛び近い星のコア (数百〜数万 DN 相当) を 1.0 で正規化すると、**高輝度側の量子化ステップが粗くなる** (1.0 付近で ≈0.001, 100.0 付近で ≈0.0625) |
| 根拠 | IEEE 754 binary16 の構造 (指数 5 ビット, 仮数 10 ビット)。`numerical-analysis.md` F-04 参照 |
| 影響 | 明るい星のコアの累積誤差が ~1e-4 相対で蓄積する可能性。星のフラックス測定には十分だが、スタック後の引き伸ばしで高輝度部の階調ステップが見える可能性は低い (N フレーム平均で誤差は √N 分散される) |
| 改善案 | Float16 のまま維持しつつ、累積バッファのみ Float32 化 (StackPixelCombiner 内) を検討 |
| 代替案 | 全面 Float32 化 — メモリ 2 倍 (24 MP で ~288 MB/フレーム相当) |
| 検証方法 | 200 フレーム合成スタックで Float16 vs Float32 の RMSE 比較 |
| 優先度 | Low |
| 確信度 | Medium (影響の実測が必要) |
| 分類 | 追加検証が必要 |

### RAW-05: エクスポートが 8-bit (JPEG/HEIF/PNG 系) のみ

| 項目 | 内容 |
| --- | --- |
| 対象 | `StackImageExporter.write` (StackImageExporter.swift:18–77) |
| 問題 | JPEG (q=0.95) / HEIF (q=0.92) / TIFF / PSD で出力。TIFF/PSD は入力 CGImage のビット深度を引き継ぐが、スタック後の Float16 → 8-bit 変換のタイミング・ディザの有無が明示されていない。JPEG/HEIF は不可逆圧縮 |
| 根拠 | a.md §5「量子化誤差・ガンマ変換のタイミング」の観点 |
| 影響 | 累積したサブ DN の情報 (N フレーム平均で得られた 1/√N のノイズ低減) が 8-bit 丸めで失われる。スタッキングの恩恵の一部がエクスポート段で消える |
| 改善案 | 16-bit TIFF/PSD エクスポートの明示オプション (`kCGImageDestinationLossyCompressionQuality` ではなくビット深度指定) |
| 代替案 | — |
| 検証方法 | 16-bit TIFF 出力のヒストグラムと Float16 元データの比較 |
| 優先度 | Medium |
| 確信度 | High (エクスポート経路は確認済み) / Medium (現状の実際のビット深度の確認が必要) |
| 分類 | 画質改善の余地がある |

### RAW-06: CFA / デモザイク処理を直接制御していない

| 項目 | 内容 |
| --- | --- |
| 対象 | 全体アーキテクチャ |
| 現状 | Bayer CFA への直接アクセス・自前デモザイクは行わない。デモザイクは OS デコーダに委譲 |
| 評価 | 自前デモザイク (Bilinear / Malvar-He-Cutler / RCD 等) を実装しない限り、チャンネル間のデモザイク由来の相関 (偽色, Zipper artifact) は制御できない。天体写真ではリング型デモザイク (RCD) や Super-Pixel が使われることがある |
| 影響 | OS デコーダの品質に依存。一般的な撮影では許容範囲だが、高周波な星像での偽色の抑制余地がある |
| 改善案 | (長期) CFA レベルでのスタッキング (デモザイク前 stack) は Siril 等でも実装が難しい上級手法。現実的には RAW-01/02 の線形化制御を先に実施し、CFA 直接処理は要望があれば検討 |
| 代替案 | — |
| 検証方法 | 偽色アーティファクトの定量 (色チャンネル間の相関) |
| 優先度 | Low |
| 確信度 | High (現状は確認済み) |
| 分類 | 現状維持が適切 (上級機能として将来検討) |

### RAW-07: カラーチャンネルごとのノイズ差が考慮されない

| 項目 | 内容 |
| --- | --- |
| 対象 | スタッキング統計全般 (StackRejection 系) |
| 問題 | クリッピングはピクセル (RGB 同時) 単位で行われ、チャンネルごとのノイズ差 (Bayer の G2 vs B, カラーマトリクス後の相関) を考慮しない。デモザイク後の RGB はチャンネル間で相関を持つため、チャンネル独立のクリッピングは偽の外れ値判定を生む余地がある |
| 根拠 | デモザイク済みデータのチャンネル間相関はデモザイク手法に依存し、一般に正の相関を持つ |
| 影響 | クリッピングの効率が若干低下する程度。画質への影響は小さい |
| 改善案 | チャンネル別スケールの推定と正規化 (黒レベル・ゲーム依存) — 効果は小さく優先度低 |
| 代替案 | — |
| 検証方法 | チャンネル別ノイズ分散の測定と、クリッピング率の比較 |
| 優先度 | Low |
| 確信度 | Medium |
| 分類 | 現状維持が適切 |

### RAW-08: RAW 回帰テストが環境変数依存

| 項目 | 内容 |
| --- | --- |
| 対象 | テストスイート |
| 現状 | RAW デコードの回帰テストは `ASTRUX_RAW_REGRESSION_DIR` 環境変数がある場合のみ実行される |
| 問題 | CI で RAW パイプラインの検証が常時走らない |
| 改善案 | 小さい合成 RAW (DNG) をリポジトリに同梱し、常時実行の線形性テストを追加 |
| 検証方法 | テストの追加自体 |
| 優先度 | Medium |
| 確信度 | High |
| 分類 | テスト不足 |

## 3. 総合評価

### 3.1 ガンマ変換のタイミング (a.md §5)

| 段階 | 状態 | 評価 |
| --- | --- | --- |
| デコード (RAW→ピクセル) | **制御なし** — デコーダ任務 | RAW-01, RAW-02 で問題 |
| ワークスペース | extendedLinearSRGB, Float16 | 良好 (RAW-03) |
| スタッキング計算 | 線形空間で実施 | 良好 |
| 重心・統計 | 線形 RGB で実施 | 良好 |
| エクスポート | 8-bit 不可逆/可逆 | RAW-05 で改善余地 |

「可能な限り線形光量の状態で計算されているか」という問いへの答え:
**スタッキング本体は線形。ただし入口 (デコード) の線形性が保証されないため、
エンドツーエンドでは線形性が未保証**。これが本監査での最重要指摘 (RAW-01/02, High)。

### 3.2 Black / White Level / Linearization

- アプリ側で black level / white level / linearization table を処理していない (デコーダに委譲)。
- ImageIO / CIRAWFilter は black/white level を内部的に処理するが、その値をアプリから
  取得していないため、ノイズモデル (ゲイン, read noise) を使った統計処理との整合が取れない。
- 影響: 分散ベースの重み付け (将来の S-02 改善) を行う際、チャンネル・機種ごとの
  ゲイン差を正しく扱えない。

### 3.3 既存 OSS との比較

| 項目 | Astrux | Siril | Astropy / ccdproc |
| --- | --- | --- | --- |
| RAW デコード | OS デコーダ (制御なし) | LibRaw (DCRAW 系, 明示的パラメータ) | — (FITS 前提) |
| Black/White level | デコーダ任務 | LibRaw が処理, ユーザ設定可 | ccdproc.subtract_bias 等で明示 |
| 線形性 | 未保証 (RAW-01/02) | リニア出力が既定 | FITS はリニア前提 |
| デモザイク | OS デコーダ | 複数アルゴリズム選択可 (VNG, RCD 等) | — |
| CFA 直接スタック | 非対応 | 対応 (CFA stack) | — |
| ベイヤー ノイズ | チャンネル区別なし | チャンネル区別のオプションあり | ccdproc で分離可能 |

- Siril が LibRaw でデコードを完全制御するのに対し、Astrux は OS 標準デコーダに委譲。
  Apple プラットフォーム向けの設計判断としては合理的だが、線形性の保証が弱点。
- Astropy エコシステムは FITS (既にリニア) を前提とするため直接比較は不可だが、
  bias/dark/flat による較正の重要性を示している。

## 4. 参考文献

- Apple Developer Documentation: `CGImageSourceCreateImageAtIndex(_: Options)` — ImageIO デコードオプション。
- Apple Developer Documentation: `CIRAWFilter` — RAW 処理パラメータ (boost, tone curve 等)。
- Apple Technical Note: Core Image RAW processing の既定動作。
- Malvar, H. S., He, L., Cutler, R. (2004). *High-Quality Linear Interpolation for Demosaicing of Bayer-Patterned Color Images*. ICASSP 2004. — デモザイクの標準手法 (比較用)。
- LibRaw / DNG SDK ドキュメント — black/white level と linearization の標準的な扱い。
- Siril 公式ドキュメント (RAW preprocessing の章)。
