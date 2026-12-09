# Astrux

iPhone・iPad・Macで星景写真を位置合わせスタックするアプリです。SLSライクなワークフローを目標に、ProRAW/HEIF/JPEGの複数枚入力から、星空を揃えてノイズを低減し、地上を自然に保持することを目指します。

## 現在の実装 (V1)

- 入力
  - iPhone・iPadでは写真ライブラリから、Macではファイル選択ダイアログから複数枚を取り込み (スタックには2枚以上)
  - ProRAW (.dng) / HEIF / JPEG を含む画像入力
  - 保存済みプロジェクトを再開すると「横向き」を解除し、星の検出結果と地上ブラシマスクも取り込み時の画像の向きに合わせて復元
  - プロジェクトを再開しても取り込み時の画像名を維持
- 星位置合わせ
  - Grayscale -> Gaussian Blur -> LoG近似 -> Threshold で星候補抽出
  - RANSACライクな回転+平行移動推定
  - フレームごとに基準画像へアライン
- スタック
  - Mean Stack (ノイズ低減)
  - Lighten Stack (明るい星優先)
  - ノイズ低減の目安をUI表示 ($1 / \sqrt{N}$)
- 地上保護
  - モデルを組み込んだビルドでは「地上を自動検出」で基準写真からマスクを作成。ブラシで手動補正でき、検出前のマスクには「戻す」で戻せる
  - マスクぼかしで空と地上を自然にブレンド
- 出力
  - iPhone・iPadではカメラロール保存・共有、Macでは保存先を指定して書き出し
  - JPEG / HEIF / TIFF / PSD(フラット) 書き出し
  - 画像のエンコードとファイル書き込みはバックグラウンドで実行 (Macでは保存先の確定後)

## ユーザーフロー

アプリを新規起動すると、ホーム画面の上で Rock Salt の「Astrux」を手書きのように描き、銀河の線画を回転させます。起動時の読み込みは並行して進み、バックグラウンドからの復帰時は再生しません。「視差効果を減らす」がオンの場合は、演出も待ち時間も省略します。

写真選択 -> 解析 -> 星位置合わせ -> スタック -> 保存

ホームの本のアイコンから「マニュアル」の目次を開けます。編集画面の本のアイコンは、現在の工程の説明を開きます。各項目の意味と調整の目安は、設定を変更せずに確認できます。

編集画面の下部にある Liquid Glass の工程バーから、利用可能な工程へ直接移動できます。iPhone・iPadでは従来どおり、設定パネルを左右にスワイプして工程を切り替えられます。
Before / After 比較中は、画像上のドラッグで工程パネルは開閉しません。パネルの開閉には矢印ボタンを使います。
工程を切り替えると、画像プレビューの拡大率と表示位置がリセットされます。

「スタック」工程の「位置合わせを確認」では、合成前に空の位置合わせを確認できます。星を覆いすぎないよう、基準写真の星には小さな丸、比較写真の星には小さな十字を重ね、「補正前／補正後」で切り替えます。写真ごとに、一致した星の数と補正後のズレ（元画像座標での RMS、単位 px）、または空のスタックから除外されることを表示します。
プレビューはピンチやボタンで拡大縮小できます。拡大中はドラッグで表示位置を動かし、同じ拡大位置のまま「補正前／補正後」を比較できます。

## ロードマップ

- V2
  - 空/地上分離精度の向上
- V3
  - SLS互換モード
  - Sky only stack + Foreground preserve + blend
  - Median / Sigma Clipping / Winsorized Sigma Clipping

## ビルド

Xcodeで [Astrux.xcodeproj](./Astrux.xcodeproj) を開き、実行先に `My Mac` または iPhone・iPad を選択してください。対応OSは macOS 26.5以降、iOS・iPadOS 26.5以降です。

コマンドラインでは `make build` で Mac 向けにビルドし、`make run` で起動できます。`make test` は共有スキームのユニットテストを実行します。iOS Simulator を使う場合は、たとえば `make test DESTINATION='platform=iOS Simulator,name=iPhone 17'` のように、インストール済みのデバイスを指定してください。

`make lint` はアプリ・テスト・Swift CLI ツールの書式を検査し、`make fmt` で自動整形できます。`make complex` は同じ範囲の循環的複雑度を検査します（SwiftLint が必要です。未導入なら `brew install swiftlint`）。

### 地上検出モデルの組み込み

学習済みモデルはリポジトリに含めていません。Xcode 27以降を用意し、`uv` で以下を実行してからビルドします。

```sh
uv run --no-project --python 3.12 \
  --with coremltools==9.0 --with coreai-torch==0.4.4 \
  --with segmentation-models-pytorch==0.6.0 --with numpy==2.3.5 --with torch==2.15.0 \
  python tools/export_skywater_model.py
```

このコマンドは [SkyWater-Seg](https://huggingface.co/Realcat/skywater_seg) の固定版を取得し、`SkyWaterSeg.mlpackage` と `SkyWaterModels.bundle` 内の `SkyWaterSeg.aimodel` を生成します。Core AI対応環境ではCore AIを優先し、使えない場合はCore MLに切り替わります。Core ML形式だけを生成するには末尾に `--core-ml-only` を追加してください。どちらの場合も推論は端末内で行い、写真は送信しません。モデルなしでも手描きマスクとスタックは使えます。
