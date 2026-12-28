# スタックの外れ値除外：Kappa Sigmaと関連方式

外れ値除外では、位置合わせ済みの同じ座標から値を集め、値が大きく外れたコマの寄与を取り除く。たとえば衛星の軌跡が1枚だけに写っていれば、その座標では他のコマと比べて明るい値になる。判定は画像全体やRGBベクトルに対してではなく、リニアRGBの各座標・各チャンネルに対して独立に行う。

## Kappa Sigma Clipping

その時点で残っている値を $x_1,\dots,x_N$ とし、平均 $\mu$ と標本標準偏差 $s$（分母 $N-1$）を計算する。設定値 $\kappa$ は標準偏差そのものではなく、許容範囲を何倍に広げるかを表す。

$$
\mu=\frac{1}{N}\sum_i x_i,\qquad s=\sqrt{\frac{1}{N-1}\sum_i(x_i-\mu)^2},
\qquad \mu-\kappa s\le x_i\le\mu+\kappa s.
$$

範囲外を取り除き、残った値から平均と偏差を計算し直す。[`sigmaClipped`](../../Astrux/processing/StackPixelCombiner.swift#L492) は入力を昇順に並べて受け取るため、区間外の先頭と末尾を落とすだけで判定できる。次は中央値方式との共通部分を、読みやすさのため `filter` に置き換えた抜粋である。

```swift
for _ in 0..<5 where values.count >= 3 {
    let average = values.reduce(0, +) / Float(values.count)
    let variance = values.reduce(Float.zero) {
        $0 + ($1 - average) * ($1 - average)
    } / Float(values.count - 1)
    let mid = values.startIndex + values.count / 2
    let median = values.count.isMultiple(of: 2)
        ? (values[mid - 1] + values[mid]) * 0.5 : values[mid]
    let center = centerOnMean ? average : median
    let radius = sigma * sqrt(variance)
    let kept = values.filter { center - radius <= $0 && $0 <= center + radius }
    guard !kept.isEmpty, kept.count < values.count else { break }
    values = ArraySlice(kept)
}
```

Kappa Sigmaは平均を中心にし、`sigmaClipMean` は中央値を中心にする。分散はどちらも平均から計算する。反復は最大5回で、残りが3点未満、除外がない、または全点が除外される場合は、そこで止めて直前の値を平均する。上下の境界値ちょうどは残す。統合側では $\kappa$ を $0.1$–$100$ に制限する。

たとえば $[0,0,0,0,1,4]$ に $\kappa=1.7$ を使うと、1回目で4が外れ、2回目は平均 $0.2$、偏差 $0.447$、上限 $0.96$ となって1も外れる。結果は0である。反復が必要なのは、大きな外れ値が平均と標準偏差を押し上げ、別の外れ値を最初の区間内に残す場合があるからだ。逆に、枚数が少ない場合や外れ値が多い場合は、期待した値が外れるとは限らない。

## 中央値・順位・ばらつきを使う別方式

以下の $M$ は現在の中央値、$s_{N-1}$ は上と同じ分母 $N-1$ の標本標準偏差である。どの方式も同じ定義を使うので、同じ $\kappa$ は同じ厳しさを表す。[`StackRejection`](../../Astrux/processing/StackRejection.swift) の方式は、どの値を除外するかだけでなく、除外後に値を置換するかどうかも異なる。

| 方式 | 判定と最終出力 |
| --- | --- |
| Percentile Clipping | $M\pm w\lvert M\rvert$ に入る値を1回の判定で残す。$w$ は既定0.2で、5〜50%の範囲で変えられる。両側の幅が同じなので、対称な雑音では結果が偏らない。空なら中央値。順位で切る通常のPercentileとは異なる。 |
| MAD | $\operatorname{MAD}=\operatorname{median}_i\lvert x_i-M\rvert$ とし、$M\pm1.4826\kappa\operatorname{MAD}$ の外を除く。 |
| Median Sigma | $M\pm\kappa s_{N-1}$ の外を $M$ で置換する。値の個数は減らさず平均する。 |
| Winsorized Sigma | $M$ の両側を半径 $1.5s$ で丸めた値から、$s\leftarrow1.134\,s_{N-1}$ を最大25回計算する。半径は増やさず、相対変化が $0.0005$ 以下で止める。最後は元の未丸めの値を $M\pm\kappa s$ で判定する。 |
| Linear Fit | 昇順の順位 $i$ に対する最小二乗直線 $\hat x_i=a+bi$ を求め、$\lvert x_i-\hat x_i\rvert$ が平均絶対残差の $\kappa_{\mathrm{LF}}$ 倍を超える値を除く。尺度が標準偏差ではなく、正規分布の裾は直線から離れやすいため、他方式と共通の $\kappa$ は使わず、専用の係数（既定5.0、2.5〜10）を持つ。 |
| Generalized ESD | 平均から最も離れた値について $R=\max_i\lvert x_i-\mu\rvert/s_{N-1}$ を求め、Rosnerの両側検定の臨界値と比較する。有意水準は0.05、候補除外は最大 $\lfloor N/5\rfloor$ 個。最後に有意だった段階の残りを平均する。 |

8bitの写真では、ノイズが1階調より小さいと多くのコマが同じ値になり、MADやWinsorizedの $s$ が0に近づく。そのままでは、四捨五入で隣の階調になっただけの値まで外れ値とみなす。そこで、8bitの写真を含むスタックでは、MADとWinsorized Sigmaの許容幅を、$M$ の明るさでの1階調の幅（sRGBの復号曲線の傾き × 1/255、1割の余裕を含む）より狭くしない。

MAD、Median Sigma、Winsorized Sigmaは3点以上、Linear Fitは4点以上で判定し、外側の除外または置換は最大5回とする。Generalized ESDは途中の段階が非有意でも、次の候補を調べる。手元の枚数が5枚未満では除外候補が0件となり、通常の平均を返す。

## 枚数と棄却の下限

外れ値は平均と標準偏差を自分で押し上げるため、枚数が少ないとどれほど明るくても区間の外に出ない。外れ値が1枚で他の値がそろっている極限では、偏差と標準偏差の比は次の値を超えない。

| 方式 | 比の上限 | $\kappa=2.5$ で必要な枚数 |
| --- | --- | ---: |
| Sigma Clip(中央値中心) | $\sqrt N$ | 7 |
| Kappa Sigma(平均中心) | $(N-1)/\sqrt N$ | 9 |
| Median Sigma(中央値中心) | $\sqrt N$ | 7 |

[`StackRejectionGuide`](../../Astrux/processing/StackRejectionGuide.swift) は、実際の統合処理に外れ値を1つ加えた値の列を渡し、結果に残るかどうかを調べる。残る場合はスタック設定の画面で警告し、必要な枚数と、その枚数で働く方式を示す。方式を自動で変えることはない。

## 地平線用の順位トリム

Min Horizon NoiseとMax Horizon Accuracyの統合値は、どちらも中央値中心のSigma Clippingを適用してから、残った値の順位区間の25%–75%を平均する。両端を同じだけ落とすので、対称な雑音では結果が明るい側にも暗い側にも偏らない。各値に幅1の区間 $[i,i+1)$ を割り当て、$[0.25N,0.75N)$ との重なりを重みとする。

$$
w_i=\max(0,\min(i+1,0.75N)-\max(i,0.25N)),\qquad
I=\frac{\sum_iw_ix_i}{0.50N}.
$$

たとえば残りが5点なら順位区間は $[1.25,3.75)$ で、中央の3点に $0.75,1,0.75$ の重みが入り、両端の2点は使わない。方式間で異なるのは地平線の扱いで、マスクがある場合、Noiseは境界をぼかし、Accuracyはワープ前に空を切り出して硬い境界で合成する。
