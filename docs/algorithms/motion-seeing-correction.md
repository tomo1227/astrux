# 追尾ズレ・撮影ブレ・シーイングの補正

追尾ズレは既知の方向の線状PSFを仮定する。撮影ブレの2方式は選択星から2次元カーネルを作り、固定するか、画像とともに更新する。シーイングの複数フレーム方式はPSFを固定したまま、独立した元コマを観測として追加する。[共通の逆畳み込み](./deconvolution.md)で定義した観測 $y$、推定画像 $x$、予測演算 $H$、逆投影 $B$ を使う。

## 追尾ズレ：7点のMotion PSFとWiener

水平・垂直・右下・右上から方向を一つ選ぶ。単位方向ベクトルを $d$ とし、中心を含む $-3$ から $+3$ までの7点 $td$ に各 $1/7$ の質量を置く。斜めは $(1,\pm1)/\sqrt2$ に正規化し、非整数座標の質量は周囲4画素へ双線形で分配する。たとえば水平なら中心から左右3 pxの7画素が等重みで、端点間の距離は6 pxである。「7 px」はこの実装でのタップ数に対応する。

タイル一辺を $S$、各格子点の重みを $k_{ij}$ とすると、Wienerに渡す応答は次の式になる。カーネルが中心対称のため、実装はコサイン成分だけを求める。

$$
h(f_x,f_y)=\sum_{i,j} k_{ij}\cos\!\left(\frac{2\pi}{S}(f_x i+f_y j)\right).
$$

方向・長さは画像から測定しない。したがって、方向が場所によって変わる回転ブレや、長さが異なる追尾ズレには、このPSFがそのまま一致するわけではない。対応コードは [`trackingDirection`](../../Astrux/processing/SharpeningMethod.swift#L40) と [`SharpeningSpectrum` の追尾用初期化](../../Astrux/processing/SharpeningSpectrum.swift#L36)。

## 撮影ブレ：星像から作ったカーネルで復元

[`StarPSF.estimatedKernel`](../../Astrux/processing/StarPSF.swift#L63) は、処理前のスタックから選択星の輝度パッチを取る。各 $21\times21$ px パッチの外周中央値を $b$ とし、中央 $9\times9$ px のピークについて、背景との差が $0.01$ を超え、値が $0.98$ 未満であることを確認する。ピーク中心の $11\times11$ px を取り出し、星ごとに背景を引いて総和を1にそろえる。

$$
q_j(p)=\frac{\max(0,Y_j(p)-b_j)}
{\sum_{p'}\max(0,Y_j(p')-b_j)}.
$$

有効な星が3個以上あれば、位置 $p$ ごとに $q_j(p)$ の中央値（偶数件では中央のうち大きい方）を取り、総和が1になるよう再正規化する。星ごとの正規化により、明るい1個の星の画素値がそのまま集計を支配することはない。ピークは整数画素でそろえ、測定範囲を超える尾やサブピクセル位相は推定しない。このカーネルに含まれる星像の広がりは、撮影ブレ・レンズの収差・大気の影響に分解していない。

位置ごとの中央値と再正規化は、Swiftでは次のようになる（抜粋）。`kernels` には各星で総和を1にそろえたカーネルが入る。

```swift
var median = (0..<(kernelSide * kernelSide)).map { i in
    let values = kernels.map { $0[i] }.sorted()
    return values[values.count / 2]
}
let sum = median.reduce(0, +)
guard sum > 0 else { throw SharpeningProcessor.Failure.insufficientKernelStars }
for i in median.indices { median[i] /= sum }
```

[`estimatedKernelDeconvolution`](../../Astrux/processing/SharpeningProcessor.swift#L748) は、このカーネルをタイル間で共通に使い、画像だけをRichardson–Lucyで6回更新する。非対称PSFの向きを区別するため、vImageへ渡す配列は予測側だけを反転し、逆投影側では元の順序を使う。

## 撮影ブレ：ブラインド逆畳み込み

[`blindDeconvolution`](../../Astrux/processing/SharpeningProcessor.swift#L767) は、上のカーネルに下限 $10^{-5}$ を設けて再正規化し、タイルごとの初期値とする。画像のRichardson–Lucy更新を2回行ったあと、画像を固定してカーネルを1回更新する。この組を4巡行う。

固定した画像 $x$ に対し、$r=y/\max(\epsilon,Hx)$ を改めて計算する。$\mathcal F$ をタイルの2次元FFTとすると、$\mathcal F^{-1}(\overline{\mathcal Fx}\,\mathcal Fr)$ は周期相互相関である。中心からのオフセット $d$ の相関値を $C(d)$ として、$11\times11$ の支持範囲だけを更新する。

$$
k'(d)=k(d)\sqrt{\max\!\left(\epsilon,\frac{C(d)}{\max(\epsilon,\sum_p x(p))}\right)},
\qquad k_{\mathrm{next}}(d)=\frac{k'(d)}{\sum_{d'}k'(d')}.
$$

平方根によって、比をそのまま掛ける場合よりも1回の変更が小さくなる。最後のカーネル更新後に画像を再計算するわけではなく、最後の画像更新で得た像を出力に使う。未知の画像とPSFを同時に推定するため解は一意とは限らない。カーネルはタイルごとに変化し、ノイズや継ぎ目が目立つ場合がある。

## シーイング：単一画像と複数フレーム

単一画像のRichardson–LucyまたはWienerは、[共通の処理](./deconvolution.md)の固定Gaussianでスタックを復元する。複数フレーム方式は同じ $\sigma=1.1$ px のGaussianを全コマに仮定するが、入力スタックを初期値とし、元コマそれぞれを観測として使う。コマごとのPSFや大気揺らぎは推定しない。

[`restorationFrames`](../../Astrux/ImageStackProcessor.swift#L268) はベース写真を先頭にした元画像の最大16枚から、選別と再位置合わせを行い、等倍にワープして背景を正規化する。地上固定時にマスクが指定されていれば位置合わせと背景正規化に空マスクを使い、境界精度優先ではワープ前に空を切り出す。それ以外では地上を観測から一律に除外しない。復元には処理対象と基準写真の画像範囲が一致し、準備後のコマが2枚以上必要である。Drizzle出力は対象外である。

[`multiFrameDeconvolution`](../../Astrux/processing/SharpeningProcessor.swift#L694) は、コマ $j$ の線形輝度を $y_j$、有効範囲のアルファを $m_j$ とする。アルファが $0.001$ 以下なら観測重みは0である。位置合わせ後の全コマでぼけ $H$ が同じと仮定するため、反復ごとの予測 $Hx_t$ は1回だけ求める。

$$
D=\sum_j Bm_j,\qquad
x_{t+1}=x_t\frac{\sum_j B\bigl(m_jy_j/\max(\epsilon,Hx_t)\bigr)}{D}
\quad (D>\epsilon).
$$

$D\le\epsilon$ の画素は更新せず、6回の反復で終了する。星像の品質スコアは元コマの選別に関係し得るが、復元式の観測重みはアルファであり、スタックのフレーム重みを引き継ぐ方式ではない。残留位置ずれやフレーム間のPSF差があれば、同じぼけを仮定した予測と一致しない。
