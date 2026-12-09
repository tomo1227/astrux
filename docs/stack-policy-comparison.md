# StarStackerとSirilのスタック・合成方式の比較

比較対象は、星を基準に位置合わせした空のスタック、固定カメラで撮影した地上のスタック、空と地上の合成です。表の **×** は、その用途に直接対応する標準設定がないことを示します。汎用の機能を使って手動で再現する方法は、説明欄に記載しています。

| ポリシーの種類 | アルゴリズム名 | StarStackerの場合 | Sirilの場合 | 説明 |
|---|---|---|---|---|
| 星stackポリシー | 単純平均 | `mean` | Average（外れ値除去なし） | 星を揃えた後、同じ位置の画素を平均してランダムノイズを減らす。 |
| 星stackポリシー | 中央値 | `median` | Median | 同じ位置の画素値の中央値を取る。一部のフレームにだけ写る飛行機や衛星の軌跡を抑えやすい。 |
| 星stackポリシー | 最大値 | `max` | Pixel Maximum | 最も明るい値を残す。飛行機やホットピクセルも残りやすい。 |
| 星stackポリシー | 分位点出力 | `percentile(p)` | × | 指定した分位点をそのまま出力する。`p = 0.5` は中央値。 |
| 星stackポリシー | σクリップ平均 | `sigma_clip_mean` | Average + Sigma Clipping | 外れ値の除外を繰り返し、残った値を平均する。StarStackerは上下の判定に共通の閾値を使い、Sirilは上下に別々の閾値を設定できる。 |
| 星stackポリシー | フレーム加重平均 | `weighted_mean` | Average + Weighting | StarStackerは基準画像との背景の差に応じて重みを決める。Sirilでは星数・wFWHM・背景ノイズ・積算時間から重みの基準を選べる。 |
| 星stackポリシー | Percentile Clipping付き平均 | × | Average + Percentile Clipping | 外れ値の除外を一度だけ行い、残った値を平均する。分位点そのものを出力する方式とは異なる。Sirilでは6枚以下のスタックを用途として挙げている。 |
| 星stackポリシー | MADクリップ平均 | × | Average + MAD Clipping | 標準偏差の代わりに、中央値からの絶対偏差の中央値（MAD）を使って外れ値を判定する。 |
| 星stackポリシー | 中央値置換付き平均 | × | Average + Median Sigma Clipping | 外れ値を同じ位置の画素値の中央値で置き換えてから平均する。 |
| 星stackポリシー | Winsorized σクリップ平均 | × | Average + Winsorized Sigma Clipping | 極端な値の影響を抑えてばらつきを推定し、外れ値を除く。 |
| 星stackポリシー | ESDクリップ平均 | × | Average + Generalized ESD | 統計検定で複数の外れ値を検出する。Sirilでは50枚を超えるような、入力枚数の多いスタックに向く。 |
| 星stackポリシー | 線形フィットクリップ平均 | × | Average + Linear Fit Clipping | 並べた画素値に直線を当てはめ、そこから外れる値を除く。 |
| 星stackポリシー | 加算 | × | Sum | 同じ位置の画素値を足し合わせる。Sirilでは入力の正規化や外れ値除去を行わず、主に惑星画像に使う。 |
| 星stackポリシー | 最小値 | × | Pixel Minimum | 同じ位置で最も暗い値を取る。Sirilでは主に、シーケンスの黒い縁を検出して切り抜くために使う。 |
| 地上stack | 単純平均 | `mean` | × | 固定カメラで撮影した画像を使い、星の位置合わせに用いた変換をかけずに地上の画素値を平均する。 |
| 地上stack | 中央値 | `median` | × | 一時的な車のライトなどを抑えやすい。 |
| 地上stack | 最大値 | `max` | × | 各位置の最も明るい値を残す。一時的なライトも残りやすい。 |
| 地上stack | 分位点出力 | `percentile(p)` | × | 地上の各位置で、画素値の指定分位点を出力する。 |
| 地上stack | σクリップ平均 | `sigma_clip_mean` | × | 地上の各位置で外れ値を除き、残った画素値を平均する。 |
| 地上stack | フレーム加重平均 | `weighted_mean` | × | 地上の背景が基準画像に近いほど、その画像の重みを大きくする。 |
| 合成ポリシー | マスク付き線形合成 | `hard_mask` | × | マスクに追加のぼかしをかけずに合成する。Sirilでは空・地上・マスクを別途用意し、マスクの値を `M` として、Pixel Mathで `空 × M + 地上 × (1 − M)` を計算できる。 |
| 合成ポリシー | 固定幅ガウスぼかし＋マスク合成 | `alpha_blend` | × | マスクを半径2.5 pxでぼかしてから合成する。Sirilでは、ぼかしたマスクを用意すれば `hard_mask` の行に示した式で合成できる。 |
| 合成ポリシー | 可変幅ガウスぼかし＋マスク合成 | `feather_blend` | × | 地平線をなじませる幅を調整する。Sirilでは、任意の幅でぼかしたマスクを別途用意する。 |
| 合成ポリシー | 地上の露出補正＋フェザー合成 | `exposure_merge` | × | 地上画像の露出を補正してから、境界をぼかして空と合成する。Sirilで再現するには、合成前に地上画像の露出も補正する。 |
| 合成ポリシー | 輝度ガイド付きマスク合成 | `luminance_guided_blend` | × | 空の輝度に応じて境界のぼかし方を変える。Sirilで再現するには合成用のマスクを別途作る。 |
| 合成ポリシー | 画像外周のフェザー | × | Borders feathering | モザイクの継ぎ目をなじませる。対象は地平線ではなく、入力画像の外周。 |
| 合成ポリシー | 重なり領域の正規化 | × | Normalization on overlaps | モザイクを合成する前に、画像が重なる領域を使って明るさの補正量を求める。 |

Sirilで地上を別の画像シーケンスとして処理する場合は、汎用の平均や中央値を使えます。空と地上を手動で合成する場合、Pixel Mathは表に示した式を計算するために使います。

## 参考

- StarStacker：[スタックアルゴリズム](./stack-algorithm.md)、[合成アルゴリズム](./blending-algorithm.md)
- Siril：[Stacking](https://siril.readthedocs.io/en/stable/preprocessing/stacking.html)、[Pixel Math](https://siril.readthedocs.io/en/stable/processing/pixelmath.html)
