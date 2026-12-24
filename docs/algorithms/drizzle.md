# RGB Drizzle：サブピクセルのずれを使う再構成

通常の補間は、1枚の入力から変換先の画素値を求める。Drizzleは、各コマで少しずつ異なる位置に写った入力画素を、より細かい共通格子に割り当てる。Astruxでは、**RGB Drizzleは再サンプリング方式**、**Drizzle Integrationは被覆率と品質重みを使う統合方式**である。[`skySampling`](../../Astrux/Models.swift#L33) は、Drizzle Integrationを選んだ際、サンプリングが等倍なら2×へ切り替え、すでに選択された2×／3×は維持する。

## 入力画素をドロップとして置く

[`sampleStack`](../../Astrux/processing/StackResamplingKernel.metal#L26) は、出力画素の中心を元の解像度で表し、逆変換した位置の周囲 $5\times5$ 個の入力画素を候補にする。候補ごとに、入力画素の中心を順変換で基準画像上へ投影する。投影先では一辺 $0.8$ px の軸平行な正方形（ドロップ）として扱う。回転や歪みで変わる入力画素の四隅を投影するのではなく、中心だけを変換する近似である。

倍率を $m$、投影中心と出力画素中心の各軸の距離を $d_x,d_y$ とする。出力画素の半幅は元の解像度で $h=0.5/m$ なので、各軸の重なり $\ell$ と出力画素面積で割った重み $a$ は次のとおりである。

$$
\ell(d)=\max(0,\min(0.4,d+h)-\max(-0.4,d-h)),
\qquad a=\ell(d_x)\ell(d_y)m^2.
$$

Metalの面積計算だけをSwiftに置き換えると、次のようになる。

```swift
let halfPixel: Float = 0.5 / scale
func overlap(_ distance: Float) -> Float {
    let d = abs(distance)
    return max(0, min(0.4, d + halfPixel) - max(-0.4, d - halfPixel))
}
let coverage = overlap(dx) * overlap(dy) * scale * scale
```

たとえば2×で $d_x=0.25$、$d_y=0$ のとき、重なりは $0.40\times0.50$、出力画素面積は $0.50\times0.50$ なので被覆率は $0.80$ になる。カーネルはコマ内の候補を乗算済みRGBAで加算し、累積アルファが1を超えるときはRGBA全体をアルファで割る。次の統合段には、そのコマが出力画素をどれほど覆ったかがアルファとして渡る。

## コマ間の加重平均と欠損

コマ $j$ の被覆率を $\alpha_j$、線形RGBを $C_j$、品質重みを $q_j$ とすると、Drizzle Integrationの出力は次式である。品質重みなしなら $q_j=1$ とする。

$$
C_{\mathrm{out}}=\frac{\sum_j \alpha_jq_j C_j}{\sum_j\alpha_jq_j}.
$$

[`combineStreamingStrip`](../../Astrux/processing/StackPixelCombiner.swift#L237) の1画素分を要約すると次のとおりである。Drizzle Integrationでは最小アルファ [`minimumAlpha`](../../Astrux/processing/StackPixelCombiner.swift#L140) を $0.0001$ に下げるため、実装は有限のRGBだけを使い、アルファが $0.0001$ 未満の候補は除く。

```swift
for sample in samples where sample.alpha >= 0.0001 {
    let rgb = sample.premultipliedRGB / sample.alpha
    let weight = sample.frameWeight * sample.alpha
    sum += rgb * weight
    totalWeight += weight
}
let output = totalWeight > 0 ? sum / totalWeight : .zero
```

たとえば値 $0.2$ と $0.6$ のコマがそれぞれ $0.75$、$0.25$ を覆い、品質重みが同じなら結果は $0.3$ である。通常のMeanとRGB Drizzleを組み合わせた場合も被覆率は平均に使う。中央値などの方式では、被覆のあるコマを候補にするが、順位には被覆率を掛けない。どのコマにも観測がない出力画素は透明とし、[空の統合と合成](../../Astrux/ImageStackProcessor.swift#L145)で最初の採用コマの補間画像を下に重ねる。

地上固定時は地上を星と一緒にワープせず、同じ倍率に拡大して別の地上stack方式で統合する。出力は最大1億6000万画素で、iPhone・iPadではメモリ不足でも中止する。倍率は出力格子の細かさであり、細部の復元量ではない。元コマに同じ端数のずれしかなければ、新しく埋められる位置が少ない。入力はデモザイク済みRGBなのでCFA/Bayer Drizzleには対応しない。
