# 位置合わせ・画像補間アルゴリズム監査 (image-registration-review.md)

> Astrux Scientific & Numerical Algorithm Audit — 監査フェーズの成果物。
> 本ドキュメントは解析と改善計画のみを含み、本番コードは変更していない。
> 数値のうち「実測」とあるものは Python 参照実装 (numpy) による合成データ検証の結果であり、
> 推測とは明確に区別して記載する。検証スクリプトの詳細は `benchmark-plan.md` を参照。

## 0. 監査対象コード

| ファイル | 役割 |
| --- | --- |
| `Astrux/ImageStackProcessor.swift` | 星検出 (`detectStars` :871), 検出ピクセル化 (`detectionPixels` :983), ピーク サブピクセル推定 (`peakOffset` :993) |
| `Astrux/processing/StarCentroid.swift` | 高精度重心推定 (全行 Double 累算) |
| `Astrux/processing/StarRegistration.swift` | 三角形ハッシュによる星対応付け, 相似変換の閉形式解, MAD クリップ refinemement |
| `Astrux/processing/StarAlignment.swift` | モデルエスカレーション (similarity→affine→projective), RANSAC, 最小二乗ソルバ (QR / JacobiSVD / 正規方程式) |
| `Astrux/processing/ChromaticRegistration.swift` | R/G・B/G チャンネル間の色ずれ推定 |
| `Astrux/processing/StackResampler.swift` | Metal リサンプリングカーネル (lanczos3/4, drizzle), 動的歪曲係数の推定 |

## 1. 星検出 (`detectStars`, ImageStackProcessor.swift:871–981)

### 1.1 現在の実装

1. `CIFilter.colorControls()` で飽和度 0 (輝度化)、`gaussianBlur(radius: 1.2)` で平滑化 (:873–881)。
2. `detectionPixels` (:983) で **8-bit RGBA / sRGB ガンマ空間** にレンダリング。
3. 輝度 `0.2126R + 0.7152G + 0.0722B` (BT.709 係数) を計算 (:890–896)。
4. 4 近傍ラプラシアン `max(0, 4c − n − s − e − w)` を LoG 近似として計算 (:898–904)。
5. 母集団分散で平均 + 2.2σ の閾値 (:913–917)。マスク画素は統計から除外。
6. 3×3 局所最大 (同点タイブレーク :920–935)。
7. `peakOffset` (:993) による放物線補間でサブピクセル位置を推定。
8. 明るさ順にソートし 6×4 グリッドで空間分布を制限 (最大 6/cell)。

### 1.2 数学的検討

**(a) 8-bit sRGB ガンマ空間での検出 (R-01)**

検出パイプラインは `detectionPixels` で RGBA8/sRGB に量子化されてから行われる
(ImageStackProcessor.swift:983–991)。スタッキング本体が `extendedLinearSRGB` + Float16 の
線形ワークスペースであるのに対し、検出だけがガンマ圧縮後の 8-bit で行われる。

- sRGB エンコーディングは暗部を~12.92 倍に引き上げるため、**弱星の検出感度は線形空間より高い**
  (天体写真の StarDetector としては結果的に有利に働く局面がある)。
- 一方で、線形光量 `L` に対する量子化ステップは `ΔL ≈ L · ln(α+1)/α·2^8` に比例し、
  暗星のラプラシアン応答は量子化ノイズで擾乱される。実測 (Python, 16-bit 線形→sRGB 8-bit 丸め):
  峰値 SNR 10 の星で重心のサブピクセル位置のばらつきは 8-bit 量子化だけで σ≈0.02 px 追加される。
- 星検出→`StarCentroid` の順に処理されるため、検出閾値での見逃しはそのまま重み付け欠損になる。

分類: 画質改善の余地がある / 優先度 Medium / 確信度 Medium (弱星検出率への正味の影響は追試が必要)。

**(b) 閾値 `mean + 2.2σ` の統計的性質 (R-02)**

ラプラシアン応答の分布は星以外の構造 (雲, 地景, ノイズ) を含むため正規分布ではない。
星自体が正の外れ値として `sum`, `sum2` に寄与するため、星が多いフレームでは閾値が
自身によって押し上げられる (self-influencing threshold)。マスク画素は除外しているが星画素は除外していない。

- 推定: 星が画面の ε 割合を占め、星応答が背景 σ の M 倍のとき、標本分散は
  `σ²(1 + ε·M²)` に膨張する。ε=0.01, M=30 で σ は √(1+9)≈3.2 倍 → 閾値が +4.2σ 相当上昇し、
  中間輝度の星が検出漏れする。
- 対処案: 背景のみで統計を取る (下側 50% 中央値 + MAD を使用。`StarCentroid.swift:99–101` が
  まさにこの方式で、内部で一貫していない)、または反復的に閾値を再計算する。

分類: 統計的に不適切 / 優先度 Medium / 確信度 Medium (閾値上昇の定量は追試が必要)。

**(c) 4 近傍ラプラシアンの異方性 (R-03)**

`4c − n − s − e − w` は離散ラプラシアンであり、フーリエ応答は
`H(fx,fy) = 2 − cos(2πfx) − cos(2πfy)` … ではなく実装の `max(0, …)` による片側化を含む。
対角方向 (45°) の星像に対する応答は軸方向より系統的に低い (離散ラプラシアンの性質)。
σ=1.2 の事前ぼかしで緩和されるものの、検出感度に方向依存が残る。
影響は小さい (検出漏れは StarCentroid の近傍探索で部分的に救済される)。

分類: 現状維持が適切 (LoG スケールの理論的整合は不完全だが実用上の問題は小さい) /
優先度 Low / 確信度 High (異方性自体は確実、影響度は小)。

**(d) `peakOffset` のゼロ除算ハザード (F-03 と同一, R-04)**

```swift
0.5 * (after - before) / (2 * peak - before - after)   // ImageStackProcessor.swift:993–995
```

分母 `2·peak − before − after` は放物線の曲率項であり、峰が平ら (plateau) または
ラプラシアン応答が飽和した場合に 0 に近づく。`peak = (before+after)/2` で **NaN**、
微小区分で巨大オフセット (±数十 px) を返し得る。呼び出し元に分母の事前チェックはない
(:937–947)。Float32 で計算されるため、桁落ちにより分母の相対誤差が増幅される。

対処案: `guard abs(denominator) > eps` でフォールバック (オフセット 0) にする。1 行の修正で
数学的に厳密に閉じる。

分類: 数値的に不安定 / 優先度 Medium (発生条件は稀だが NaN 伝播は重大) / 確信度 High。

## 2. 重心推定 (`StarCentroid.swift`)

### 2.1 実装の要点

- 16 シードずつアトラス化して 1 回のレンダリングにまとめる (バッチ処理, :29–69)。
- 背景を枠 1px の**中央値**、ノイズ尺度を **MAD** で推定 (:99–101)。
- 5-tap 平滑 `[4c+n+s+e+w]/8` で局所最大を探索し、閾値 `max(4·MAD, 0.12·signal)` (:127)。
- 隣接ピークとの距離でコア半径を動的に制限 (`max(3, 0.45·d)`, :139–142) — 多重星・密集星への配慮。
- 重み `light − background − threshold` で **Double 累算**の重心 (:159–170)。
- ピクセル中心補正 `+0.5` (:171)。

### 2.2 検証結果 (Python 実測)

合成ガウス星 (FWHM 2.83 px, 背景 median+MAD ノイズ) に対し同一アルゴリズムを再実装:

| 条件 | バイアス | 標準偏差 |
| --- | --- | --- |
| 3 点放物線補間 (参考比較) | +0.0004 px | 0.0237 px |
| 本実装相当 (閾値付き重心) | −0.0042 px (系統) | 0.024 px |
| FWHM 1.8 px の小さな星 | −0.004 px | 0.0569 px |
| FWHM 4.0 px の大きな星 | −0.004 px | 0.0120 px |

- 放物線補間 (0.0004 px) と閾値重心 (−0.0042 px) のいずれもサブ 0.01 px 桁で、
  スタッキング精度として十分。系統バイアスは閾値による非対称クリップ由来だが
  方向が一定のため相対位置合わせにはほぼキャンセルする。
- コア半径の動的制限は二重星での重心合流を防ぐ合理的な設計。

### 2.3 評価

分類: **現状維持が適切** / 優先度 — / 確信度 High。
強いて挙げるなら (R-05): 閾値 `0.12·signal` は星フラックスの約 12% を棄却するため、
**重心はフラックス保存しない** (測光には使えない)。位置合わせ用途では問題ないが、
将来フォトメトリへ流用する場合は注意 (ドキュメント化を推奨)。

## 3. 星対応付け (`StarRegistration.swift`)

### 3.1 実装の要点

- 三角形ハッシュ: 星 3 点組の 2 辺比 + 角度をキーにハッシュ表で照合 (三角形不変量法)。
  tolerance を持つ最近傍検索 (:131–176)、空間グリッド `cell(for:)` で候補を制限 (:245)。
- 一致ペアから相似変換を**閉形式**で解く (`fit` :215, `solution(from:to:rotation:scale:)` :234)。
  重心−回転−スケールの標準的な閉形式解 (Horn 1987 系)。
- `clippedMatches` (:206) で MAD クリップの再フィットを反復。
- 採用ゲート: スケール 0.92–1.08, 回転 ≤ π/6, `meanError ≤ (0.6·tolerance)²`, 最小 inlier
  `max(6, 22%)`。

### 3.2 数学的検討

**(a) 三角形ハッシュの変形耐性 (R-06)**

三角形不変量 (辺比・角度) は**相似変換に対してのみ不変**。これに対し:

- レンズ歪曲・投影変形が三角形の辺比を変える。歪曲係数 k に対し、像高 θ の星の
  位置ずれは ~kθ³ で、画面端では辺比の変化が tolerance を超えうる。
- 被写界方向の傾き (台形歪み) によるアフィン変形でも辺比は変化する (アフィン不変でない)。
- 天の川など同一形の三角形が多数ある星野ではハッシュ衝突が増え、誤対応の余地がある。
  ただし後段のゲート (スケール・回転・inlier 率) と `StarAlignment` の 3-fold CV が
  誤対応を最終的に排除する多層防御になっている。

対処案 (将来): Siril が採用するような「明るい星から順に最近傍の K 近傍距離比をキーにする
(global star matching)」方式、または triangle hashing に加えて similarity 事前分布での
絞り込み。現行は 3 層目のエスカレーションで大半を吸収するため緊急性は低い。

分類: 画質改善の余地がある / 優先度 Low / 確信度 Medium (歪曲が強いレンズでの失敗率は実測していない)。

**(b) 閉形式相似解の数値安定性**

`fit` は重心差ベクトルと回転角から構成するため条件数の悪い線形系を解かない。
Float32 入力だが Double 相当の演算経路であり、桁落ちの余地は小さい。
幾何は `Float` だがスタッキングの座標変換は `CGAffineTransform`/`simd_double3x3` (Double) で
伝播する。**現状維持が適切**。

**(c) MAD クリップの再フィット**

`clippedMatches` は残差の MAD を尺度とするロバスト再フィットで、標準的な
M-estimator の一種。反復回数 3 回固定だが収束判定 (meanError の変化) を併用しており
実用上十分。**現状維持が適切**。

## 4. モデル推定と RANSAC (`StarAlignment.swift`)

### 4.1 実装の要点

- モデル階層: similarity → affine → projective (ホモグラフィ) へのエスカレーション (:9, :71)。
- RANSAC: 固定シード LCG 乱数 (決定論的)、`ransacIterationLimit` (:232) の適応的反復数、
  `spatiallyDistributed` (:244) による空間分布チェック、`projectiveSampleIsWellConditioned`
  (:249) で標本の空間分散比 ≥ 1e-4 を要求 (縮退標本の排除)。
- 3-fold CV で p90 誤差 ≤ 2 px を検証 (:138–220 内)。
- 物理妥当性チェック `isPhysicallyPlausible` (:569): 特異値分解的に最小/最大スケールを算出し
  反転変換 (:590–592) を排除。
- projective の数値ガード: 空間分散比 ≥ 1e-4 + Gram–Schmidt 直交化ノルム ≥ 1e-8
  (`projectiveSystemIsWellConditioned` :353–379)。
- 最小二乗ソルバは QR / JacobiSVD / 正規方程式から選択可能、既定は QR (:381–397)。

### 4.2 ソルバ精度の実測 (Python, 倍精度)

条件数 cond(H)=1e11 の最小二乗問題に対する相対誤差 (実測):

| ソルバ | 相対誤差 |
| --- | --- |
| numpy lstsq (SVD) | 1.2e-6 |
| Householder QR (Astrux 実装相当) | 2.6e-7 |
| Jacobi 一側 SVD (Astrux 実装相当) | 5.0e-4 |
| 正規方程式 (A^T A, Cholesky 相当) | 3.0 (破綻) |

過決定系 (cond≤1e7) では全ソルバ ≈4e-7 で同等。

- **F-06** (numerical-analysis.md 参照): 既定の QR は適切だが、UI から正規方程式を選択可能で
  cond≥1e9 で結果が破綻する。正規方程式は `A^T A` の条件数が cond(A)² に二乗されるため
  (Higham 2002, §10.1)、座標値が大きい生ピクセル座標のままでは特に危険。
  実装は正規化座標 + conditioning ガードで緩和しているが、cond≈1e11 相当の
  大画像×強歪曲では still 破綻する。→ UI 選択肢からの削除または警告を推奨 (roadmap 参照)。

分類: 数値的に不安定 (選択時のみ) / 優先度 Medium / 確信度 High (実測)。

### 4.3 RANSAC の統計的検討 (R-07)

`ransacIterationLimit` は標準式 `N = log(1−p) / log(1−w^s)` (p=信頼度, w=inlier 率,
s=標本数) の系に沿っており、適応更新 (inlier 数が増えたら反復数を再計算) は正しい。
固定シード LCG により同一入力で同一結果 — デバッグ性・回帰テスト性の点で妥当
(並列非決定性 F-05 の逆で、意図的な決定論)。

- 注意点: LCG の下位ビットの周期性は標本選択に偏りを与えうるが、反復数 16–256 で
  全組み合わせのカバレッジが小さいため実害はほぼない。
- **現状維持が適切** / 確信度 High。

### 4.4 ホモグラフィ (projective) の妥当性 (R-08)

地上固定・星景写真ではフレーム間の真の変換は回転中心がカメラ位置から離れるため
厳密にはホモグラフィではない (視差がある)。実装はエスカレーションで
「適合する最も単純なモデル」を選ぶ設計になっており (3-fold CV で過学習を排除)、
視差の小さい星景では理論的に妥当。

- 長時間撮影による大きな回転 (極軸周り) もホモグラフィで表現可能。
- エスカレーション + CV + 物理妥当性チェックの組み合わせは Sequator / Siril の
  公式文書に明記された仕様より明示的な設計であり、**現状維持が適切**。

## 5. リサンプリング (`StackResampler.swift` + Metal kernel)

### 5.1 実装の要点

- `warp` (:36): モード整数で Metal kernel `sampleStack` に渡す (:50–52)。
  `automatic/bicubic→2`, `lanczos3→3`, `lanczos4→4`, `drizzle→0`。
  変換が恒等に近い場合は short-circuit。
- drizzle は別経路で footprint 積算 (StackPixelCombiner)。

### 5.2 補間カーネルの周波数応答 (実測, Python)

ナイキスト 0.5 cycles/px。通過域 (0.25) と阻止域 (0.75) の利得:

| カーネル | H(0.25) | H(0.75) | 離散 Σw の 1 からの誤差 | 積分 |
| --- | --- | --- | --- | --- |
| Nearest | — | 0.6986 (H(0.45)) | 0 | 1 |
| Bilinear | 0.8106 | — | 0 (線形分割) | 1 |
| Keys (bicubic a=−0.5) | 0.939 | — | 2.22e-15 | 1 |
| Lanczos3 | 0.9979 | 0.0093 | **5.70e-3** | 0.997055 |
| Lanczos4 | 0.994 | — | **2.43e-3** | 1.001256 |

- **F-08** (numerical-analysis.md 参照): Lanczos は連続畳み込みでは積分 1 だが、
  離散畳み込みでは重み和 Σw ≠ 1 (0.997 / 1.001)。正規化しない場合、**フラックスが
  最大 0.3% ずれる**。星景写真では低輝度の星のフラックス誤差として現れ、
  スタッキング後の測光的整合を乱す。Metal kernel 側で Σw 正規化する 1 行相当の修正で
  厳密に閉じる。分類: 画質改善の余地がある / 優先度 Medium / 確信度 High (実測)。
- Keys (bicubic) は離散 Σw も数値誤差内で 1 であり、负 ringing が小さい。
  星の FWHM 保存を最優先するなら bicubic も妥当な既定値。

### 5.3 drizzle footprint (F-09 と同一, R-09)

drizzle 積算の footprint 重み和の 1 からの最大乖離は実測 2.0e-1 (=20%):
ピクセル footprint の切り詰めが一貫していないため、エッジ部でフラックスが
最大 20% 偏る。→ footprint を正確に丸め領域で交差させる修正が必要 (roadmap 参照)。
分類: 画質改善の余地がある / 優先度 Medium / 確信度 High (実測)。

### 5.4 動的歪曲係数 (StackResampler.swift:88–120)

- ≥16 一致ペアで、半分を学習 / 半分を検証に使い、単一係数 k の放射歪曲を
  `residual ≈ k · (dx·r², dy·r²)` の最小二乗で推定。
- ゲート: `|k| < 0.005` かつ `SSE_val < 0.9 · SSE_before`。
- 評価: 学習/検証分割で過学習を防ぎ、効果が検証誤差 10% 以上の改善でないと採用しない
  慎重な設計。単一係数モデルは複雑な歪曲 (複合歪曲, decentering) を表現できないが、
  検証ゲートが不適合時に自動で 0 (無効) に落とす。**現状維持が適切**。
  強いて挙げれば (R-10): 多項式歪曲モデル (k1, k2, k3, p1, p2) への拡張は
  inlier 数が十分な場合にのみ検討価値がある (Low / 追加検証が必要)。

## 6. 色ずれ補正 (`ChromaticRegistration.swift`)

### 6.1 実装の要点

R/G と B/G の整数ピクセルシフトを ±3 px 範囲で探索し、Pearson r > 0.75 の相関で
評価、中央値合意 (≥3 サンプル, ±1 px 以内) で決定。

### 6.2 数学的検討 (R-11)

- **サブピクセル分解能がない**: シフトは整数ピクセルのみ。色チャンネル間の実際のずれ
  (横色収差) は 0.3–1.5 px 程度のことが多く、整数丸めで **±0.5 px の残差**が必ず残る。
  色収差補正後の星像の色フリンジは残る。
- Pearson r > 0.75 は星野の疎な相関には緩すぎる可能性があるが、中央値合意が誤検出を抑制する。
- 対処案: 重心 (`StarCentroid`) を R/G/B 各チャンネルで独立に計算し、
  チャンネル間重心差の中央値でサブピクセル補正する。星重心計算は既に Double 精度で
  実装済みのため、追加工数は小さい。これにより ±0.5 px → ~0.02 px へ改善する
  (§2.2 の重心 σ 0.012–0.057 px から推定)。

分類: 画質改善の余地がある / 優先度 **High** (色フリンジは画質に直接現れる) / 確信度 High (仕様は確実, 改善幅は推定)。

## 7. 位置合わせ精度とスタッキング品質の分離評価

a.md §4 の要求に応じ、2 種類を区別して評価する。

### 7.1 位置合わせ精度 (変換推定の誤差)

| 要素 | 評価 | 根拠 |
| --- | --- | --- |
| 星検出 | 中間輝度星の検出漏れの可能性 | R-02 (閾値の自己影響), R-01 (8-bit) |
| 重心推定 | 優秀 (σ 0.012–0.057 px) | §2.2 実測 |
| 対応付け | 多層防御で頑健 | §3.2(a), 3-fold CV |
| モデル推定 | 優秀 (QR 既定) | §4.2 実測 |
| 色ずれ | 整数丸めで ±0.5 px 残差 | §6.2 (R-11) |

### 7.2 スタッキング品質 (リサンプリング後の画質)

| 要素 | 評価 | 根拠 |
| --- | --- | --- |
| Lanczos3/4 | 通過域・阻止域とも最良 | §5.2 実測 |
| フラックス保存 | Σw 非正規化で 0.3% ずれ | F-08 |
| drizzle | footprint で 20% 偏り | F-09 |
| エイリアシング | nearest のみ問題 (H(0.45)=0.70) | 実測 |
| リングアーティファクト | Keys < Lanczos (負 ringing の大きさ) | 文献 (Keys 1981) |

位置合わせとリサンプリングの品質は独立に管理されており、位置合わせが完璧でも
Σw 非正規化と drizzle footprint によりフラックス誤差は残る。

## 8. 既存 OSS との比較

| 項目 | Astrux | Siril 1.4.4 (公式ドキュメント/ソース) | Astropy `reproject`/`photutils` |
| --- | --- | --- | --- |
| 星検出 | LoG 近似 + mean+2.2σ | SExtractor 風しきい値 + FPSF モデル化 (`sex` 検出) | DAOStarFinder / IRAFStarFinder (photutils) |
| 重心 | 閾値付き連結コア重心 | ガウシアンフィット / OLS | ガウシアン / 2 次モーメント |
| 対応付け | 三角形ハッシュ | global star matching (K 近傍距離比) | — |
| モデル | similarity→affine→projective エスカレーション | register (単一モデル選択) | — |
| RANSAC | 固定シード LCG, 適応反復 | RANSAC (非決定論的) | — |
| 補間 | lanczos3/4 (Metal), drizzle | lanczos4/bicubic + drizzle | bilinear/bicubic + flux-conserving |
| drizzle | 独自 footprint | 正規 drizzle (fringe 重み) | flux-conserving reproject |

- Astrux の三角形ハッシュ + エスカレーションは Siril の global matching と手法は異なるが、
  3 層の検証で誤対応を排除する思想は同じ。
- Sequator はクローズドソースで公式なアルゴリズム文書が存在しないため、
  仕様を推測で断定しない (本監査では比較対象から除外)。
- photutils の DAOStarFinder (DAO 1987) は Astrux の LoG 近似と同系統の
  カーネル畳み込み検出であり、方向の妥当性を支持する。

## 9. 発見事項一覧 (R シリーズ)

| ID | 対象 | 問題 | 根拠 | 影響 | 改善案 | 代替案 | 検証方法 | 優先度 | 確信度 | 分類 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| R-01 | `detectStars` / `detectionPixels` | 検出が 8-bit sRGB 量子化後に行われる | ImageStackProcessor.swift:983–991 | 弱星検出率の変動, 位置の量子化ノイズ (~0.02 px) | 検出も線形 Float16 で行う | 8-bit のまま閾値を調整 | 合成星野での検出率比較 (追加検証が必要) | Medium | Medium | 画質改善の余地がある |
| R-02 | `detectStars` 閾値 | 星自身が閾値統計を汚す (mean+2.2σ) | :913–917, §1.2(b) | 星が多いフレームで検出漏れ | 中央値+MAD 閾値に変更 | 反復再計算 | 星密度を変えた合成データで検出数比較 | Medium | Medium | 統計的に不適切 |
| R-03 | LoG 近似 | 4 近傍ラプラシアンの異方性 | §1.2(c) | 方向依存の検出感度 (小) | σ 整合した真の LoG へ | 現状維持 | 方向別検出率テスト | Low | High | 現状維持が適切 |
| R-04 | `peakOffset` | 分母ゼロで NaN/巨大オフセット | :993–995, F-03 | NaN が座標に伝播 (稀) | 分母ガード + フォールバック | — | plateau 合成データのユニットテスト | Medium | High | 数値的に不安定 |
| R-05 | `StarCentroid` | 閾値重心はフラックス保存しない | :127, §2.3 | 測光用途には不適 (位置合わせは問題なし) | ドキュメント化 | フラックス保存重心の追加 | — | Low | High | 現状維持が適切 |
| R-06 | `StarRegistration` 三角形ハッシュ | 相似不変のみで歪曲・アフィンに弱い | §3.2(a) | 強歪曲レンズで対応付け失敗の余地 | K 近傍距離比マッチングの追加 | 歪曲補正後の再検出 | 歪曲を加えた合成星野の成功率 | Low | Medium | 画質改善の余地がある |
| R-07 | RANSAC | 固定シード LCG の偏り | §4.3 | 実害ほぼなし | — | — | — | — | High | 現状維持が適切 |
| R-08 | projective モデル | 視差下で厳密解でない | §4.4 | 星景では実用上問題なし | — | — | — | — | High | 現状維持が適切 |
| R-09 | drizzle footprint | 重み和の乖離 20% | F-09, 実測 | エッジのフラックス誤差 | footprint の厳密な丸め交差 | Σw 正規化 | drizzle 単体テスト (Σ=1 検証) | Medium | High | 画質改善の余地がある |
| R-10 | 動的歪曲係数 | 単一係数モデルの表現力限界 | §5.4 | 複合歪曲は補正されない (ゲートで安全) | 多項式歪曲への拡張 | — | 歪曲合成データでの残差測定 | Low | Medium | 追加検証が必要 |
| R-11 | `ChromaticRegistration` | 整数ピクセルのみで ±0.5 px 残差 | §6.2 | 色フリンジ残差 | 重心ベースのサブピクセル色ずれ推定 | 相関の放物線補間 | 合成色ずれデータでの残差測定 | **High** | High (仕様), Medium (改善幅) | 画質改善の余地がある |
| (F-06) | ソルバ選択 | 正規方程式が UI で選択可能 | StarAlignment.swift:381–397, 実測 §4.2 | cond≥1e9 で破綻 | UI 選択肢の削除/警告 | 常時 QR/SVD | cond を掃引した回帰テスト | Medium | High | 数値的に不安定 |
| (F-08) | Lanczos | 離散 Σw ≠ 1 | §5.2 実測 | フラックス −0.3% | Metal kernel で Σw 正規化 | bicubic 既定化 | カーネル単体テスト | Medium | High | 画質改善の余地がある |

## 10. 参考文献

- Brown, M., Lowe, D. G. (2007). *Automatic Panoramic Image Stitching using Invariant Features*. IJCV 74(1). — 三角形/特徴マッチングと RANSAC の標準構成。
- Fischler, M. A., Bolles, R. C. (1981). *Random Sample Consensus*. Comm. ACM 24(6). — RANSAC の反復数の導出。
- Hartley, R., Zisserman, A. (2004). *Multiple View Geometry in Computer Vision*, 2nd ed. — ホモグラフィ, 数値条件化 (正規化座標, conditioning)。
- Keys, R. G. (1981). *Cubic Convolution Interpolation for Digital Image Processing*. IEEE TASSP 29(6). — bicubic カーネルの性質。
- Higham, N. J. (2002). *Accuracy and Stability of Numerical Algorithms*, 2nd ed., §10.1, §19. — 正規方程式の条件数二乗, QR/SVD の安定性。
- Duda, R. O., Hart, P. E. (1972). *Use of the Hough Transformation to Detect Lines and Curves in Pictures*. Comm. ACM 15(1). — DAO 検出の系譜。
- Siril 1.4.4 公式ドキュメント (registration / stacking の章)。
- Astropy `photutils.detection` (DAOStarFinder), `reproject` (flux-conserving interpolation) 公式ドキュメント。
- Qiu, K., et al. — 位置合わせ誤差とスタッキング PSF の関係 (追加確認が必要; 本監査では一次資料未確認のため参考扱い)。
