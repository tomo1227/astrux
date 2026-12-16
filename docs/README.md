# アルゴリズムの実装資料

## 補正・ノイズ除去・鮮鋭化

| 用途 | 文書 | 内容 |
| --- | --- | --- |
| 星像PSFの当てはめ | [PSF推定](./psf-estimation-algorithm.md) | Gaussian／Moffatの当てはめ、星の採択条件、FWHM |
| PSFを使った復元式を確認する | [共通の逆畳み込み](./deconvolution-algorithm.md) | Richardson–Lucy、Wiener、Split Bregman、空間変動PSF、タイル処理 |
| レンズ収差を補正する | [光学収差補正](./optical-correction-algorithm.md) | コマ収差、サジタルコマフレア、非点収差、RGB位置合わせ、色別PSF |
| 追尾ズレ・撮影ブレ・シーイングを補正する | [ブレとシーイングの補正](./motion-seeing-correction-algorithm.md) | 7点のMotion PSF、星像カーネル、ブラインド逆畳み込み、複数フレーム復元 |
| スタック後の輝度ノイズを減らす | [ノイズ除去](./denoising-algorithm.md) | Non-local Means、Wavelet、BM3D |
| スタックまたはノイズ除去結果の細部を強調する | [鮮鋭化](./sharpening-algorithm.md) | アンシャープマスク、多重解像度、外部TIFF連携 |
| Linearスタックを表示用に変換する | [Stretching](./stretching-algorithm.md) | MTF、Asinh、ヒストグラム変換、Unsharp Maskによる局所コントラスト |
| Linear画像を数式で合成する | [Pixel Math](./pixel-math-algorithm.md) | 複数画像の画素演算、関数、出力の切り詰め・再スケール |

星像を使う補正方式は、必要なPSFを実行時に個別に推定する。Stretchはスタック画像の16-bit浮動小数点Linearデータを保持し、補正・復元はStretch結果があればそれを、なければスタック後の画像を入力にする。ノイズ除去は補正後（補正しない場合はStretch結果またはスタック後）、鮮鋭化はノイズ除去後に適用する。

## 星検出・スタック・合成

- [星検出](./star-detection-algorithm.md)
- [位置合わせとスタック](./stack-algorithm.md)
- [スタックの外れ値除外](./stack-rejection-algorithm.md) — Kappa Sigma、MAD、Winsorized Sigma、地平線用トリム平均
- [RGB Drizzle](./drizzle-algorithm.md) — ドロップと出力画素の重なり、コマ間の加重平均、欠損の扱い
- [空と地上の合成](./blending-algorithm.md)
- [その他のアルゴリズム資料](./other-algorithms.md)
- [フローチャート](./algorithm-flowcharts.md)

## 他ソフトとの比較

- [スタックと合成方式](./stack-policy-comparison.md)
- [星像保護と鮮鋭化](./sharpness-policy-comparison.md)

## 性能計測履歴

- [2026-12-11：macOSでの輝度ノイズ除去（単独実行）](./performance/2026-12-11-macos-denoising.md)
- [2026-12-11：macOSでの収差補正・復元（単独実行）](./performance/2026-12-11-macos-correction.md)
- [2026-12-11：macOSでの鮮鋭化（単独実行）](./performance/2026-12-11-macos-sharpening.md)
