# レンズ収差補正：コマ・非点・色収差

コマ収差と非点収差の方式は、画面上の位置に応じて星像がどう広がるかを固定モデルで表す。色収差の方式は、選択した星からRGB間の位置差またはぼけ幅の違いを測る。色別のぼけ幅は補正時に各チャンネルから個別に推定する。

## コマ収差・サジタルコマフレア

どちらも、円形Gaussianの成分の一部を外側へずらす非対称PSFである。画像全体に対して各軸 $[-1,1]$ に正規化した座標を $(u,v)$ とし、周辺ほど大きくなる係数 $s=\min(1,\sqrt{u^2+v^2}/\sqrt2)$ を使う。$G$ を $\sigma=1.1$ px のGaussian、$T_d$ を内容を方向 $d$ へずらす演算、$w_d$ を方向別の重みとすると、実装の予測式は次のとおりである。

$$
Hx=Gx+c\sum_d (T_d-I)G(w_dx).
$$

先に元の画素へ重みを掛けるため、「出力位置で複数のぼけを混ぜる」[円形の空間変動PSF](./deconvolution.md)とは演算順が異なる。逆投影では逆方向のシフトを使い、$Br=Gr+c\sum_d w_d G((T_{-d}-I)r)$ と計算する。端ではシフト先をタイル範囲に制限する。両方式とも $B\mathbf1$ で正規化し、Richardson–Lucyを6回更新する。

| 方式 | 方向と重み | 移す成分の割合 |
| --- | --- | --- |
| コマ収差 | 外向きの水平・垂直各3 px。活性化する2方向の重みは $s(\lvert u\rvert,\lvert v\rvert)/(\lvert u\rvert+\lvert v\rvert)$ | $c s$、$c=0.25$ |
| サジタルコマフレア | 放射角 $\theta=\operatorname{atan2}(v,u)$ の $\theta\pm45^\circ$ に各 $s/2$ を割り当て、隣接する2方向へ角度で線形補間。候補は8方向、軸方向は4 px、斜めは各軸3 px | $c s$、$c=0.4$ |

たとえばサジタルコマフレアで右端中央 $(1,0)$ を選ぶと、右斜め2方向にそれぞれ $s/2$ の重みが入り、各方向に移す割合は約14.1%になる。画像中心では $s=0$ のため、非対称成分は入らず、円形Gaussianだけが残る。定数や角度は実測値ではないため、光学中心がずれている画像や、尾の方向がモデルと異なる画像では補正が一致しない。

対応コード：[`radialComaWeights`](../../Astrux/processing/SharpeningProcessor.swift#L367)、[`sagittalFlareWeights`](../../Astrux/processing/SharpeningProcessor.swift#L390)、[`asymmetricForward`](../../Astrux/processing/SharpeningProcessor.swift#L420)。

## 非点収差：固定の楕円と位置別の混合

固定の「横長」「縦長」は、各軸の幅が異なる分離可能なGaussian、$G_{\sigma_x,\sigma_y}=g_{\sigma_x}\otimes g_{\sigma_y}$ を使う。横長は $(\sigma_x,\sigma_y)=(2,1)$ px、縦長は $(1,2)$ px である。画像の位置によらず、同じ楕円PSFの周波数応答を[Wiener](./deconvolution.md)へ渡す。

一方、「放射状PSF Richardson–Lucy」は、円形 $G_{1,1}$、横長 $G_{2,1}$、縦長 $G_{1,2}$ を混ぜる。前節の $s$ を使い、中心以外での重みを次のように定める。

$$
(w_0,w_h,w_v)=\left(1-s,\ \frac{su^2}{u^2+v^2},\ \frac{sv^2}{u^2+v^2}\right).
$$

中心では $(1,0,0)$ とする。予測は $Hx=\sum_{j\in\{0,h,v\}}G_j(w_jx)$、逆投影は $Br=\sum_j w_jG_jr$ で、$B\mathbf1$ で正規化して6回更新する。左右端の中央では横長成分、上下端の中央では縦長成分が増える。斜め方向では横長・縦長の両方が入るが、斜めに回転した楕円を使うわけではない。たとえば右下隅では横長と縦長を等量混ぜる。

対応コード：[`astigmatismSigmas`](../../Astrux/processing/SharpeningMethod.swift#L50)、[`spatialAstigmatismWeights` と復元処理](../../Astrux/processing/SharpeningProcessor.swift#L569)。

1画素分の重みを計算するSwift抜粋を示す。配列の順序は円形、横長、縦長である。

```swift
let radiusSquared = x * x + y * y
let strength = min(1, sqrt(radiusSquared / 2))
result[0][i] = 1 - strength
guard radiusSquared > 0 else { continue }
result[1][i] = strength * x * x / radiusSquared
result[2][i] = strength * y * y / radiusSquared
```

## 色収差：RGB位置合わせ

[`ChromaticRegistration`](../../Astrux/processing/ChromaticRegistration.swift) は、緑を基準に赤・青の位置を1画素未満の精度で合わせる。選択星の先頭100件まで（補正画面では明るさ順）から $21\times21$ px のパッチを切り出す。緑の中央 $5\times5$ px のピークが上下端2行の平均より $0.01$ を超えて高く、かつピークが $0.98$ 未満であることを求める。

まず整数画素の範囲で大まかなずれを探す。各軸 $\pm3$ px の候補について、緑の中央 $15\times15$ px とシフト位置から採った赤または青 $C_\delta$ の正規化相互相関を比較する。上線は比較窓内の平均である。

$$
\rho(\delta)=
\frac{\sum_i(G_i-\bar G)(C_{\delta,i}-\bar C_\delta)}
{\sqrt{\sum_i(G_i-\bar G)^2\sum_i(C_{\delta,i}-\bar C_\delta)^2}}.
$$

分母を構成する各偏差平方和が $10^{-5}$ 以下の候補は除く。赤・青とも最大スコアが $0.75$ を超えた星だけを残す。

次に、緑と対象の色それぞれで光の中心を測り、その差をその星のずれとする。中心は、半径方向に $e^{-r^2/8}$ の重みを付けた重心で、重みの中心を測定結果へ動かしながら最大20回繰り返す。整数画素で求めたずれから各軸1 pxを超えて離れた星は使わない。チャンネルごとに $x,y$ の中央値（偶数件では中央2値の平均）を取る。その値から両軸とも1 px以内に入る星が各チャンネルで3個以上必要である。

採用したシフト $\delta$ に対し、出力位置 $p$ の色は入力位置 $p+\delta$ から、線形の値の双三次補間（$a=-0.5$）で読む。補間により、赤と青の細かなノイズは緑より少し滑らかになる。たとえば赤のピークが緑の右1 pxなら $\delta_x=1$ で、出力上の赤は左へ1 px移る。画面全体で同じシフトを使うため、倍率色収差のように、放射方向に量や向きが変わる色ずれは表現しない。

## 色収差：チャンネル別Gaussian PSF

RGB位置合わせが色の位置を変えるのに対し、チャンネル別PSFは色ごとのぼけ幅を補正する。[`channelGaussianScales`](../../Astrux/processing/StarPSF.swift#L46) は、処理前のスタック上で各色を独立に[円形Gaussianへ当てはめ](./psf-estimation.md)、各チャンネルで採択3件以上を要求する。各色の $\sigma$ は採択値の中央値（偶数件では中央のうち大きい方）とする。同じパッチを調べるが、採択する星の組は色ごとに異なり得る。

[`deconvolveChannels`](../../Astrux/processing/SharpeningProcessor.swift#L648) は、得られた3種類の幅でRGBをそれぞれ6回Richardson–Lucy更新する。PSFは色ごとに固定で、位置には依存しない。配置した方式の順に画素は更新されるが、色ずれや幅の測定は方式適用前の入力で済ませる。たとえばRGB位置合わせを先に並べても、位置合わせ後の画素で幅を測り直すことはない。
