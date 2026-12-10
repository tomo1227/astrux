# 鮮鋭化：細部の強調と正則化付き復元

鮮鋭化は、補正済み画像があればそれを、なければスタックを入力にする。[Richardson–Lucy、Wiener、空間変動PSF](./deconvolution-algorithm.md)は、PSFを仮定してぼける前の像を推定する。アンシャープマスクと多重解像度方式は、PSFを測定せず、元の信号と平滑化した信号の差を加える。

## アンシャープマスク

[`filter`](../Astrux/processing/SharpeningProcessor.swift#L310) は、$\sigma=1.3$ px のGaussianで輝度 $Y$ をぼかし、差を固定倍率で加える。

$$
Y_{\mathrm{out}}=Y+0.55(Y-G_{1.3}Y).
$$

たとえば元の値が $0.60$、平滑化後が $0.50$ なら、出力の輝度は $0.655$ になる。平坦な領域では差が0に近く、急な輝度変化は強まる。差にはノイズも含まれるため、失われた細部だけを選んで戻す処理ではない。

対応するSwiftの分岐では、`zip` で同じ位置の元画素と平滑化画素を組にする。

```swift
case .unsharp:
    let blurred = try blur(source, side: side, kernel: gaussian(sigma: 1.3))
    return zip(source, blurred).map { $0 + 0.55 * ($0 - $1) }
```

## 多重解像度：3段階の差分を加算

$L_0=Y$ とし、段 $\ell=0,1,2$ の新しい平滑化結果を $L_{\ell+1}$ とする。差 $L_\ell-L_{\ell+1}$ は、その段の平滑化で減った成分である。すべての方式で次の式を共有する。

$$
Y_{\mathrm{out}}=Y+\sum_{\ell=0}^2 g_\ell(L_\ell-L_{\ell+1}),
\qquad(g_0,g_1,g_2)=(0.35,0.22,0.12).
$$

| 方式 | $L_{\ell+1}$ の求め方 |
| --- | --- |
| À Trous Wavelets Transform | $L_\ell$ に対し、タップ間隔 $2^\ell$ の $[1,4,6,4,1]/16$ を横・縦に畳み込む。間は0で埋め、画像を間引かない。 |
| Multiscale Linear Transform | 各段で元の $Y$ を $\sigma=2^\ell$ px のGaussianで平滑化する。前段の結果には重ねて畳み込まない。 |
| Multiscale Median Transform | $L_\ell$ 上の各軸 $-2^\ell,0,+2^\ell$ にある9点の中央値。境界外の参照は端画素に丸める。 |

中央値方式は飛び離れた値の影響を受けにくい平滑化を使うが、除いた成分を差分として加えるため、出力の外れ値まで除去する方式ではない。À Trousの差分を増幅せず縮める方式は[Waveletノイズ除去](./denoising-algorithm.md)にあたる。

## Split Bregman：全変動で制約した逆畳み込み

[`splitBregman`](../Astrux/processing/SharpeningProcessor.swift#L866) は、$\sigma=1.1$ px のGaussianを $H$ として、次の全変動（TV）正則化付きの最小化に対応する更新を8回行う。$\nabla x$ はタイル内で周期境界を使う水平方向・垂直方向の前進差分である。

$$
\min_x \frac12\|Hx-Y\|_2^2+\lambda\sum_p \|\nabla x(p)\|_2,
\qquad \lambda=0.004.
$$

補助変数 $d$ を勾配、$b$ をその制約のずれの累積として使う。$d,b$ は0から始める。$\mu=0.65$、$h$ をPSFの実数周波数応答、$L$ を $\nabla^\mathsf T\nabla$ の周波数応答とすると、1回の更新は次のとおりである。

1. $x$ をFFTで更新する。周波数ごとに $\widehat x=(h\widehat Y+\mu\,\mathcal F[\nabla^\mathsf T(d-b)])/(h^2+\mu L)$ とする。
2. $v=\nabla x+b$ を計算する。$\|v\|_2>\lambda/\mu$ なら $d=(1-(\lambda/\mu)/\|v\|_2)v$、それ以外なら $d=0$ とする。
3. $b=v-d$ に更新する。

通常のWienerと異なり、通過する周波数成分だけでなく、復元画像の勾配も更新に影響する。全変動は小さな勾配が広範囲に残ることを抑えるため、ノイズとともに淡い構造が失われたり、なだらかな勾配が段状になったりする場合がある。8回は固定の実行回数で、収束判定や非負制約はない。

## 外部方式へのTIFF受け渡し

BlurXTerminatorとCosmic Clarity SharpenのアルゴリズムはAstrux内では実行しない。[`runSharpening`](../Astrux/ContentView.swift#L2876) は方式一覧の外部方式で処理を一時停止する。[`externalInput` と `readExternalOutput`](../Astrux/processing/SharpeningProcessor.swift#L286) は16ビットのリニアTIFFを書き出し、向き補正後の縦横サイズが同じTIFFだけを受け入れる。取り込んだ画像は8ビット／チャンネルのsRGBに変換し、残りの方式を続ける。受け渡し用TIFFが16ビットでも、元の8ビットのスタックで失った階調は復元しない。
