# StarStacker

iPhone向けのシンプルな星景写真スタッカーです。複数枚の写真を選び、星を強調しながら1枚に合成します。

## できること

- 複数の夜空写真を選択
- `Lighten` 合成（星の軌跡や明るい星を残しやすい）
- `Average` 合成（ノイズ低減向き）
- 地上（前景）保護モード
  - 地平線位置
  - 境界ぼかし量
- Before / After プレビュー（スライダー比較）
- 仕上がり画像の保存・書き出し
  - カメラロール保存
  - JPG書き出し（共有シート経由）
  - PSD書き出し（フラット画像、Lightroom取り込み用途）

## 使い方

1. アプリを起動
2. `写真を選択` で2枚以上の星空写真を選択
3. 合成方式を選択
4. 必要なら `地上を保護する` を調整
5. `スタック開始` をタップ
6. 仕上がりを Before / After で確認
7. 必要に応じて保存または書き出し

## 開発メモ

- 実装ファイル: `StarStacker/ContentView.swift`
- 画像処理: Core Image (`maximumCompositing`, `additionCompositing`, `blendWithMask`)
- UI: SwiftUI + PhotosPicker
- 保存権限: `NSPhotoLibraryAddUsageDescription`

## ビルド

Xcodeで `StarStacker.xcodeproj` を開いて実行してください。
