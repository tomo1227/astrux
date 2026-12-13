# 鮮鋭化：細部の強調と正則化付き復元

鮮鋭化は、ノイズ除去結果があればそれを、次に補正済み画像、どちらもなければスタックを入力にする。[Richardson–Lucy、Wiener、空間変動PSF](./deconvolution-algorithm.md)はPSFを仮定してぼける前の像を推定する補正・復元方式である。アンシャープマスクと多重解像度方式はPSFを測定せず、元の信号と平滑化した信号の差を加える。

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

## 外部方式へのTIFF受け渡し

BlurXTerminatorとCosmic Clarity SharpenのアルゴリズムはAstrux内では実行しない。[`runSharpening`](../Astrux/ContentView.swift#L2876) は方式一覧の外部方式で処理を一時停止する。[`externalInput` と `readExternalOutput`](../Astrux/processing/SharpeningProcessor.swift#L286) は16ビットのリニアTIFFを書き出し、向き補正後の縦横サイズが同じTIFFだけを受け入れる。取り込んだ画像は8ビット／チャンネルのsRGBに変換し、残りの方式を続ける。受け渡し用TIFFが16ビットでも、元の8ビットのスタックで失った階調は復元しない。
