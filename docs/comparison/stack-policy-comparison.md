# Astruxと他の天体・星景写真ソフトのスタックと合成

## アルゴリズムごとの対応

1行につき1つのアルゴリズムまたは処理を取り上げ、各アプリで対応する設定を横に並べます。同じ行でも、閾値や重みの計算まで一致するとは限りません。**×** は直接対応する設定がないこと、**—** は参照資料から対応を確認できなかったことを示します。

| ポリシーの種類 | アルゴリズム名 | Astruxの場合 | Sirilの場合 | Sequator | DeepSkyStacker | ASTAP | Astro-Stack | Astro Stacker | Astra | Astraios | Seti Astro Suite Pro | Starry Landscape Stacker | 説明 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 星stackポリシー | 単純平均 | `mean` | Average（外れ値除去なし） | — | Average | Average Stacking | Mean | Mean | `average` | Average + 除外なし | Simple Average（等重み時） | — | 同じ位置の画素値を等しい重みで平均する。 |
| 星stackポリシー | 中央値 | `median` | Median | — | Median | — | Median | Median | `median` | Median + 除外なし | Simple Median | — | 同じ位置の画素値の中央値を取る。 |
| 星stackポリシー | 最大値 | `max` | Pixel Maximum | — | — | — | — | — | — | — | Max Value | — | 同じ位置で最も明るい値を残す。 |
| 星stackポリシー | 分位点出力 | `percentile(p)` | × | — | — | — | — | — | — | — | — | — | 指定した分位点そのものを出力する。 |
| 星stackポリシー | σクリップ平均 | `sigma_clip_mean` | Average + Sigma Clipping | — | — | Sigma clip average | Sigma Clipping | Sigma-clipped mean | `sigma_clipped_mean` | Average + Sigma Clip | — | — | 中央値からkσを超える値を除いて平均する。Sirilは上下別の閾値を使う。 |
| 星stackポリシー | Kappa-Sigma Clipping | `kappaSigmaClipping` | — | — | Kappa-Sigma Clipping | — | Kappa-Sigma | — | — | — | Kappa-Sigma Clipping | — | 平均からkσを超える値を反復して除き、残った値を平均する。 |
| 星stackポリシー | フレーム加重平均 | `weighted_mean` | Average + Weighting | — | — | — | — | — | — | Weighted Average | Simple Average（フレーム重み指定時） | — | 画像ごとに重みを付ける。Astruxは基準画像との背景差を使う。 |
| 星stackポリシー | Drizzle Integration | `drizzleIntegration` | Drizzle / CFA Drizzle | — | Drizzle / Bayer Drizzle | — | — | — | CFA Drizzle | Drizzle 2× / 3× | — | — | 1画素未満の位置ずれを使い、各入力画素と重なる面積で加重平均して細かい出力格子を再構成する。AstruxはRGB 2× / 3×のみ。 |
| 星stackポリシー | Percentile Clipping付き平均 | `percentileClipMean` | Average + Percentile Clipping | — | — | — | — | — | — | Average + Percentile Clip | — | — | AstruxとSirilは中央値からの相対差で除外する。分位点を出力する方式とは異なる。 |
| 星stackポリシー | MADクリップ平均 | `madClipMean` | Average + MAD Clipping | — | — | — | — | — | — | — | — | — | 中央値からの絶対偏差の中央値（MAD）を使って外れ値を判定する。 |
| 星stackポリシー | 中央値置換付き平均 | `medianSigmaClipMean` | Average + Median Sigma Clipping | — | Median Kappa-Sigma Clipping | — | — | — | — | — | — | — | 外れ値を中央値に置き換えて平均する。 |
| 星stackポリシー | Winsorized σクリップ平均 | `winsorizedSigmaClipMean` | Average + Winsorized Sigma Clipping | — | — | — | — | — | — | Average + Winsorized Sigma | Weighted Winsorized Sigma Clipping | — | 極端な値の影響を抑えてばらつきを推定し、外れ値を除く。Astraの `winsorized` は値を閾値に丸めて残すため、区別する。 |
| 星stackポリシー | ESDクリップ平均 | `generalizedESDMean` | Average + Generalized ESD | — | — | — | — | — | — | Average + ESD | Extreme Studentized Deviate (ESD) | — | 統計検定で複数の外れ値を検出する。 |
| 星stackポリシー | 線形フィットクリップ平均 | `linearFitClipMean` | Average + Linear Fit Clipping | — | — | — | — | — | — | Average + Linear Fit | — | — | 並べた画素値に直線を当てはめ、そこから外れる値を除く。 |
| 星stackポリシー | 加算 | `sum` | Sum | — | — | — | — | — | — | — | — | — | 同じ位置の画素値を足す。Astruxは結果を最大値で正規化しない。Sequatorの `Accumulation` は同じ演算か確認できない。 |
| 星stackポリシー | 最小値 | `min` | Pixel Minimum | — | — | — | — | — | — | — | — | — | 最も暗い値を残す。Astraiosの `Min/Max` は両端の値を除く処理であり、最小値出力ではない。 |
| 星stackポリシー | 外れ値除外後のトリム平均 | `minHorizonNoise` / `maxHorizonAccuracy` | — | — | — | — | — | — | — | — | — | Min Horizon Noise / Max Horizon Accuracy | 外れ値除外後の分布の40パーセンタイルを中心に、50%の値を平均する。Astruxでは中央値基準のσクリップで外れ値を除く。 |
| 星stackポリシー | トリム平均 | × | — | — | — | — | — | — | — | — | Trimmed Mean | — | 分布の両端の値を除いて平均する。Starry Landscape Stackerの方式とは、事前の外れ値除外と残す範囲が異なる。 |
| 星stackポリシー | 画素ごとの適応加重平均 | × | — | — | Auto Adaptive Weighted Average | — | — | — | — | — | — | — | 同じ位置の画素値が平均から離れる度合いに応じて、重みを繰り返し計算する。 |
| 地上stack | 空・地上の分離スタック | 地上マスク＋地上stack | × | Freeze ground | — | — | — | — | — | — | — | 空マスクを使ったスタック | 固定カメラで撮った空と地上を分けて処理する。Sequatorでは4枚以上が必要。この行は処理の対応であり、個々の地上統合方式の一致を示さない。 |
| 地上stack | 単純平均 | `mean` | × | — | — | — | — | — | — | — | — | — | 星の位置合わせに使った変換をかけず、地上の画素値を平均する。 |
| 地上stack | 中央値 | `median` | × | — | — | — | — | — | — | — | — | — | 地上の画素値の中央値を取る。一時的な車のライトなどを抑えやすい。 |
| 地上stack | 最大値 | `max` | × | — | — | — | — | — | — | — | — | — | 各位置の最も明るい値を残す。 |
| 地上stack | 分位点出力 | `percentile(p)` | × | — | — | — | — | — | — | — | — | — | 地上の各位置で、画素値の指定分位点を出力する。 |
| 地上stack | σクリップ平均 | `sigma_clip_mean` | × | — | — | — | — | — | — | — | — | — | 地上の各位置で中央値からkσを超える値を除いて平均する。 |
| 地上stack | Kappa-Sigma Clipping | `kappaSigmaClipping` | × | — | — | — | — | — | — | — | — | — | 地上の各位置で平均からkσを超える値を反復して除き、残った値を平均する。 |
| 地上stack | フレーム加重平均 | `weighted_mean` | × | — | — | — | — | — | — | — | — | — | 地上の背景が基準画像に近いほど、その画像の重みを大きくする。 |
| 地上stack | Percentile Clipping付き平均 | `percentileClipMean` | × | — | — | — | — | — | — | — | — | — | 中央値からの相対差で外れ値を除き、残った値を平均する。 |
| 地上stack | MADクリップ平均 | `madClipMean` | × | — | — | — | — | — | — | — | — | — | 中央値からの絶対偏差の中央値（MAD）で外れ値を判定する。 |
| 地上stack | 中央値置換付き平均 | `medianSigmaClipMean` | × | — | — | — | — | — | — | — | — | — | 外れ値を中央値に置き換えて平均する。 |
| 地上stack | Winsorized σクリップ平均 | `winsorizedSigmaClipMean` | × | — | — | — | — | — | — | — | — | — | 極端な値の影響を抑えてばらつきを推定し、外れ値を除いて平均する。 |
| 地上stack | ESDクリップ平均 | `generalizedESDMean` | × | — | — | — | — | — | — | — | — | — | 統計検定で複数の外れ値を検出し、残った値を平均する。 |
| 地上stack | 線形フィットクリップ平均 | `linearFitClipMean` | × | — | — | — | — | — | — | — | — | — | 並べた画素値に当てはめた直線から外れる値を除いて平均する。 |
| 地上stack | 加算 | `sum` | × | — | — | — | — | — | — | — | — | — | 同じ位置の画素値を足す。結果を最大値で正規化しない。 |
| 地上stack | 最小値 | `min` | × | — | — | — | — | — | — | — | — | — | 同じ位置で最も暗い値を残す。 |
| 合成ポリシー | マスク付き線形合成 | `hard_mask` | ×（Pixel Mathで手動） | — | — | — | — | — | — | — | — | — | 空・地上・空マスクを用意し、マスクの値を `M` として `空 × M + 地上 × (1 − M)` を計算する。 |
| 合成ポリシー | 固定幅ガウスぼかし＋マスク合成 | `alpha_blend` | × | — | — | — | — | — | — | — | — | — | マスクを半径2.5 pxでぼかしてから合成する。 |
| 合成ポリシー | 可変幅ガウスぼかし＋マスク合成 | `feather_blend` | × | — | — | — | — | — | — | — | — | — | マスクを指定した幅でぼかしてから合成する。 |
| 合成ポリシー | 地上の露出補正＋フェザー合成 | `exposure_merge` | × | — | — | — | — | — | — | — | — | — | 地上画像の露出を補正し、境界をぼかしてから合成する。 |
| 合成ポリシー | 輝度ガイド付きマスク合成 | `luminance_guided_blend` | × | — | — | — | — | — | — | — | — | — | 空の輝度に応じて境界のぼかし方を変える。 |
| 合成ポリシー | 地平線付近の星像・ノイズの優先切替 | Min Horizon Noise / Max Horizon Accuracy（星stack）、境界をなじませる / 境界をはっきり分ける（星像保護） | — | — | — | — | — | — | — | — | — | Min Horizon Noise / Max Horizon Accuracy | 地平線付近のノイズを抑えるか、星の重複を抑えるかを選ぶ。Astruxでは前者が広めのぼかし、後者がワープ前の空の切り出しを使う。 |
| 合成ポリシー | 画像外周のフェザー | × | Borders feathering | — | — | — | — | — | — | — | — | — | モザイクで入力画像の外周をなじませる。地平線は対象ではない。 |
| 合成ポリシー | 重なり領域の正規化 | × | Normalization on overlaps | — | — | — | — | — | — | — | — | — | モザイクを合成する前に、重なり領域から明るさの補正量を求める。 |

Drizzle Integrationは星に限らず、同じ被写体をサブピクセル単位で位置合わせできれば地上にも適用できます。ただし、現行のAstruxは空の位置合わせ結果にだけDrizzleを適用します。地上は独立したサブピクセル位置合わせを行わず、星側と同じ出力サイズに拡大してから、指定の地上stack方式で統合します。

Min Horizon NoiseとMax Horizon Accuracyは空の統合と地平線付近の星像処理を切り替える方式で、地上stackポリシーは別に指定します。

Sirilでは、地上を別の画像シーケンスにすれば汎用の平均や中央値を使えます。ぼかしたマスクや露出補正済みの地上画像を別途用意すれば、Pixel Mathでマスク合成の式を計算できます。

Astro-Stack（Hastrabull）は、位置合わせを済ませた画像を取り込む前提です。Astraではフレームのスタックとは別に、露出別などのグループを統合する機能があり、グループのフレーム数または総露出時間で重みを付けられます。表の「フレーム加重平均」はスタック前の各画像に重みを付ける処理を指すため、このグループ統合は含めていません。

## 参考

- Astrux：[スタックアルゴリズム](../algorithms/stack.md)、[合成アルゴリズム](../algorithms/blending.md)
- Siril：[Stacking](https://siril.readthedocs.io/en/stable/preprocessing/stacking.html)、[Drizzle](https://siril.readthedocs.io/en/stable/preprocessing/drizzle.html)、[Pixel Math](https://siril.readthedocs.io/en/stable/processing/pixelmath.html)
- Sequator：[Manual](https://sites.google.com/view/sequator/manual)
- DeepSkyStacker：[Technical Details](https://raw.githubusercontent.com/deepskystacker/DSS/master/Help/english/technical.htm)、[User Guide](https://raw.githubusercontent.com/deepskystacker/DSS/master/Help/english/userguide.htm)
- ASTAP：[Stack method tab](https://www.hnsky.org/astap.htm#stack_menu2)
- Astro-Stack（Hastrabull）：[Stacking algorithms](https://github.com/Hastrabull/Astro-Stack#stacking-algorithms)
- Astro Stacker（Josefino）：[README](https://github.com/Josefino/Astro-Stacker)
- Astra：[スタック実装](https://github.com/borisfrast-oss/astra/blob/main/src/astro_process/core/stacking.py)、[グループ統合](https://github.com/borisfrast-oss/astra/blob/main/docs/06-multi-group.md)
- Astraios：[スタック実装](https://github.com/majmichu1/Astraios/blob/main/astraios/core/stacking.py)
- Seti Astro Suite Pro：[Stacking Suite実装](https://github.com/setiastro/setiastrosuitepro/blob/main/src/setiastro/saspro/stacking_suite.py)
- Starry Landscape Stacker：[バージョン1.10以降の処理手順](https://sites.google.com/site/starrylandscapestacker/processing-images-with-starry-landscape-stacker-version-1-9)
