# 補正・鮮鋭化に共通する逆畳み込み

逆畳み込みでは、ぼける前の画像 $x$ が、PSFを適用する演算 $H$ とノイズ $n$ を経て $y=Hx+n$ として観測されたと考える。一定のPSFなら $H$ は畳み込みである。位置によってPSFを変える場合は、複数のぼけを位置別の重みで組み合わせる。PSFを仮定しないコントラスト強調は[鮮鋭化](./sharpening.md)で区別する。

## Richardson–Lucy：観測と予測の比による反復

[`richardsonLucy`](../../Astrux/processing/SharpeningProcessor.swift#L820) は、負の観測値を0にし、$x_0=\max(y,\epsilon)$ から6回更新する。$\epsilon=10^{-6}$ とし、乗除と $\max$ は画素ごとの演算とする。$B$ は観測座標から復元座標へ値を戻す逆投影演算である。

$$
r_t=\frac{y}{\max(\epsilon,Hx_t)},\qquad
x_{t+1}=x_t\frac{Br_t}{\max(\epsilon,B\mathbf 1)}.
$$

モデル上の $B$ は $H$ の随伴に対応する。実装は対称カーネルと逆方向のシフトを使って逆投影し、空間領域の畳み込みでは端の画素値を延長する。このため、タイル端まで含めて厳密な行列転置とみなすことはできない。$B\mathbf 1$ による正規化は空間変動方式に使い、一定PSFの実装では分母を1とする。たとえば一定PSFで観測が予測の1.2倍で一様なら、境界の影響を受けない画素の推定値も1回の更新で1.2倍になる。

反復1回分のSwift抜粋では、`forward` が $H$、`adjoint` が $B$、`normalization` が正規化分母にあたる。

```swift
let prediction = try forward(estimate)
let ratio = zip(observation, prediction).map { $0 / max(epsilon, $1) }
let correction = try adjoint(ratio)
for i in estimate.indices {
    estimate[i] *= correction[i] / max(epsilon, normalization[i])
}
```

標準方式は $\sigma=1.1$ px の円形Gaussianを使う。空間領域のGaussianは各軸で半径 $\lceil3\sigma\rceil$ px までを取り、係数の総和を1にする。「空間変動PSF」は別の固定モデルであり、座標を画像全体に対して各軸 $[-1,1]$ に正規化した $(u,v)$ を用いて、出力位置で次のように混合する。

$$
w=\min(1,(u^2+v^2)/2),\qquad
Hx=(1-w)G_{0.85}x+wG_{1.55}x,\qquad
Br=G_{0.85}((1-w)r)+G_{1.55}(wr).
$$

ここで $G_\sigma$ は円形Gaussianによるぼかしを表す。これは中心より周辺に幅の広いPSFを仮定する方式で、放射方向に伸びる非点収差モデルや非対称なコマ収差モデルとは異なる。

## Wiener：周波数成分ごとの復元

[`wiener`](../../Astrux/processing/SharpeningProcessor.swift#L854) は、タイルを2次元FFTで変換し、周波数ごとに実数の応答 $h$ を使う。対称PSFの実数応答は [`SharpeningSpectrum`](../../Astrux/processing/SharpeningSpectrum.swift) で、離散カーネルの係数とコサインから求める。標準方式のPSFはRichardson–Lucyと同じ $\sigma=1.1$ px である。

$$
\widehat x(k)=\frac{(1+K)h(k)}{h(k)^2+K}\,\widehat y(k),
\qquad K=0.035.
$$

$K$ は画像から推定したノイズ比ではなく固定値である。単純に $h$ で割ると $h$ が0に近い周波数でノイズも増幅するが、この式では $h=0$ の成分は復元しない。総和1のPSFでは直流応答が $h(0)=1$ となり、係数 $1+K$ によって直流成分の利得は1になる。追尾ズレと固定の非点収差では、同じ式の $h$ だけを差し替える。

## Split Bregman：全変動で制約した逆畳み込み

[`splitBregman`](../../Astrux/processing/SharpeningProcessor.swift#L866) は、$\sigma=1.1$ px のGaussianを $H$ として、次の全変動（TV）正則化付きの最小化に対応する更新を8回行う。$\nabla x$ はタイル内で周期境界を使う水平方向・垂直方向の前進差分である。

$$
\min_x \frac12\|Hx-Y\|_2^2+\lambda\sum_p \|\nabla x(p)\|_2,
\qquad \lambda=0.004.
$$

補助変数 $d$ を勾配、$b$ をその制約のずれの累積として使う。$d,b$ は0から始める。$\mu=0.65$、$h$ をPSFの実数周波数応答、$L$ を $\nabla^\mathsf T\nabla$ の周波数応答とすると、1回の更新は次のとおりである。

1. $x$ をFFTで更新する。周波数ごとに $\widehat x=(h\widehat Y+\mu\,\mathcal F[\nabla^\mathsf T(d-b)])/(h^2+\mu L)$ とする。
2. $v=\nabla x+b$ を計算する。$\|v\|_2>\lambda/\mu$ なら $d=(1-(\lambda/\mu)/\|v\|_2)v$、それ以外なら $d=0$ とする。
3. $b=v-d$ に更新する。

通常のWienerと異なり、通過する周波数成分だけでなく、復元画像の勾配も更新に影響する。全変動は小さな勾配が広範囲に残ることを抑えるため、ノイズとともに淡い構造が失われたり、なだらかな勾配が段状になったりする場合がある。8回は固定の実行回数で、収束判定や非負制約はない。

## タイル処理と色の扱い

補正・復元工程は元のスタックを入力にする。ノイズ除去工程は補正結果があればそれを、なければ元のスタックを入力にする。鮮鋭化工程はノイズ除去結果、補正結果、元のスタックの順に利用可能な画像を入力にする。[`SharpeningProcessor.apply`](../../Astrux/processing/SharpeningProcessor.swift#L62) は、渡された画像に指定順に方式を適用する。通常は $512\times512$ px のタイルを処理し、中央 $384\times384$ px を出力に採用する。コマ収差、サジタルコマフレア、空間変動の非点収差を含む場合は中央 $320\times320$ px、BM3D単独なら $128\times128$ px のタイルの中央 $64\times64$ px を採用する。周辺まで計算してから中央だけをコピーする方式で、隣接タイル同士の結果を加重平均するわけではない。FFTはタイル内の周期境界を仮定するため、余白は境界の影響を減らすが、継ぎ目が出ないことまでは保証しない。

チャンネル別の補正を除き、処理対象は extended linear sRGB の輝度 $Y=0.2126R+0.7152G+0.0722B$ である。処理前後の輝度差 $\Delta Y$ にアルファを掛けた値を、乗算済みアルファ形式の各RGB成分に等しく加える。出力は16ビット／チャンネルのsRGB（空きメモリが足りない端末では8ビット）に変換する。通常の方式は空・地上を合成した画像全体に適用し、地上マスクで範囲を制限しない。複数フレーム復元の観測マスクは[シーイング補正](./motion-seeing-correction.md)で説明する。
