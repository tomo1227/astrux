# 星像のPSF推定：GaussianとMoffat

点像分布関数（PSF）は、点光源が画像上でどのように広がって写るかを表す。「PSF推定」工程では、ベース写真の選択星に円形のモデルを当てはめ、星像の幅を測る。画像の画素は変更せず、測定値も後続工程へ自動では渡さない。

## 星像の切り出し

[`StarPSF.sample`](../Astrux/processing/StarPSF.swift#L106) は、渡された位置の先頭100件までを調べる。左上原点の正規化座標 $(u,v)$ は、Core Image上の座標 $(x_{\min}+uW,\ y_{\max}-vH)$ に変換する。座標を切り下げた画素を中心に $21\times21$ px を切り出し、全体が画像内に収まり、全画素でアルファ値が $0.99$ を超えるパッチだけを使う。

[`StarPSF.estimate`](../Astrux/processing/StarPSF.swift#L32) は、リニアRGBのパッチを $Y=0.2126R+0.7152G+0.0722B$ で輝度に変換する。外周画素の中央値（偶数件では中央のうち大きい方）を背景の目安にして、中央 $9\times9$ px の最大値を探す。ピークと背景の差が $0.001$ 以下、またはピークが $0.98$ 以上なら、その星を当てはめから除外する。飽和判定はこの輝度ピークに対するもので、全RGBチャンネルの飽和を検査する方式ではない。

## 円形モデルと半値全幅

中心 $(x_0,y_0)$ からの距離を $r$ とし、画素値を背景オフセット $b$、振幅 $A$、形状 $f(r)$ で $b+Af(r)$ と表す。

| モデル | 形状 $f(r)$ | 半値全幅（FWHM、px） |
| --- | --- | --- |
| Gaussian | $\exp[-r^2/(2\sigma^2)]$ | $2\sigma\sqrt{2\ln 2}$ |
| Moffat | $(1+r^2/\alpha^2)^{-\beta}$ | $2\alpha\sqrt{2^{1/\beta}-1}$ |

半値全幅は、背景を引いたピークの半分、すなわち $f(r)=1/2$ となる半径を2倍した値である。Moffatは裾がべき乗で減衰するため、同じ中心幅でもGaussianと異なる裾を表せる。たとえば $\sigma=2$ px のGaussianはFWHMが約 $4.71$ px、$\alpha=2$ px、$\beta=2.5$ のMoffatは約 $2.26$ px になる。両モデルのスケールは同じ幅を意味しないため、幅を比較するときはFWHMを使う。

[`fit`](../Astrux/processing/StarPSF.swift#L209) のFWHM計算を、パラメータの添字を名前に置き換えて示す。`scale` はGaussianなら $\sigma$、Moffatなら $\alpha$ である。

```swift
let fwhm = model == .gaussian
    ? 2 * sqrt(2 * log(2)) * scale
    : 2 * scale * sqrt(pow(2, 1 / beta) - 1)
```

## パラメータの探索と採択

[`StarPSF.fit`](../Astrux/processing/StarPSF.swift#L134) は、中心と形状パラメータの候補を一つ固定するたびに、パッチ全体の残差平方和 $E=\sum_i(Y_i-b-Af_i)^2$ を最小にする $A,b$ を計算する。上線をパッチ内の平均とすると、実装の式は次のように書ける。

$$
A=\frac{\sum_i(f_i-\bar f)(Y_i-\bar Y)}{\sum_i(f_i-\bar f)^2},
\qquad b=\bar Y-A\bar f.
$$

探索はピーク位置、スケール $2$ px、Moffatの $\beta=2.5$ から始める。各パラメータを一つずつ増減する座標探索を最大80巡行い、1巡で改善しなければ刻み幅を半分にする。全刻み幅が $0.002$ 未満になれば終了する。$21\times21$ px のパッチでは中心をパッチ中央から各軸 $\pm4$ px、スケールを $0.5$–$7$ px、$\beta$ を $1.1$–$8$ に制限する。$A>0$ かつ振幅で割った残差 $\sqrt{E/n}/A < 0.15$ の解だけを採用する。

[`PSFStepView`](../Astrux/contents/PSFStepView.swift) には採択数、FWHMとスケールの中央値、Moffatの場合は $\beta$ の中央値を表示する。偶数件なら中央2件を平均する。採択が0件なら測定失敗とする。円形モデルには伸びの方向や非対称な尾を表すパラメータがないため、コマ収差や撮影ブレの方向をこの結果から得ることはできない。補正用の測定は[色収差補正](./optical-correction-algorithm.md)と[撮影ブレ補正](./motion-seeing-correction-algorithm.md)で別に行う。
