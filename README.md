# StarStacker

iPhone単体で星景写真を位置合わせスタックするアプリです。SLSライクなワークフローを目標に、ProRAW/HEIF/JPEGの複数枚入力から、星空を揃えてノイズを低減し、地上を自然に保持することを目指します。

## 現在の実装 (V1)

- 入力
  - PhotosPicker から複数枚選択 (2〜100枚)
  - ProRAW (.dng) / HEIF / JPEG を含む画像入力
- 星位置合わせ
  - Grayscale -> Gaussian Blur -> LoG近似 -> Threshold で星候補抽出
  - RANSACライクな回転+平行移動推定
  - フレームごとに基準画像へアライン
- スタック
  - Mean Stack (ノイズ低減)
  - Lighten Stack (明るい星優先)
  - ノイズ低減の目安をUI表示 ($1 / \sqrt{N}$)
- 地上保護
  - 地上境界の自動推定 + ブラシ手動補正
  - マスクぼかしで空と地上を自然にブレンド
- 出力
  - カメラロール保存
  - JPEG / HEIF / TIFF / PSD(フラット) 書き出し

## ユーザーフロー

写真選択 -> 解析 -> 星位置合わせ -> スタック -> 保存

## ロードマップ

- V2
  - AI Sky Detection (Vision/CoreML)
  - 空/地上分離精度の向上
- V3
  - SLS互換モード
  - Sky only stack + Foreground preserve + blend
  - Median / Sigma Clipping / Winsorized Sigma Clipping

## ビルド

Xcodeで StarStacker.xcodeproj を開いて実行してください。
