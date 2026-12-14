# ストレッチ：MTF・Asinh・ヒストグラム・CLAHE

スタック後のリニア画像に対して非線形階調変換を適用し、暗い星や淡い星雲・銀河を視認できるようにする。変換カーネルは [`StretchTransform`](../Astrux/processing/StretchTransform.swift) に共通実装され、エディタのプレビュー（Display Stretch）と画像データへの適用（Permanent Stretch）の双方から呼ばれる。プレビューは変換後の画像を見せるだけで元データを一切書き換えず、適用結果は [`StretchProcessor`](../Astrux/processing/StretchProcessor.swift) が別画像（`stretched_image.tiff`）として保存する。入力は CI がリニア拡張sRGBに正規化した `[0,1]` のプレマルチプライドRGBA浮動小数点。

## MTF（Midtones Transfer Function）

Siril `mtf.c` と同じ正規化Midtones曲線。黒点 $b$、白点 $w$、中間調 $m$ に対し、入力 $x$ をまず $n=(x-b)/(w-b)$ に正規化してから、

$$
f(n)=
\begin{cases}
0 & (n\le 0)\\
\dfrac{(m-1)\,n}{(2m-1)\,n-m} & (0<n<1,\ m\ne 0.5)\\[4pt]
n & (m=0.5)\\
1 & (n\ge 1)
\end{cases}
$$

で変換する。$m=0.5$ では恒等写像、$m<0.5$ で暗部が持ち上がり、$n=1$ で必ず1になるためハイライトの白飛びを抑えられる。`Parameters.midtones` の既定値は 0.5（無変換）で、手動MTFでは 0.001〜0.999、Black Point は 0〜0.95、White Point は 0.05〜1 に制限される。

## Asinh Stretch

setiastrosuitepro `stretch.py` と同様の逆双曲線正弦ストレッチ。出力は $f(x)=\operatorname{asinh}(k\,n)/\operatorname{asinh}(k)$（$n=(x-b)/(1-b)$、$k=stretchFactor$）で $f(1)=1$ となる。RGBでは**輝度から導いたスケール係数** $s=\operatorname{asinh}(k\,Y_n)/(Y_n\,\operatorname{asinh}(k))$ を3チャンネルで共有するため比率（色相）が保たれる。さらにSirilのRESCALEと同様、いずれかのチャンネルが1を超えたら全チャンネルを最大値で割ってクランプ時の色潤れを防ぐ。黒点は前置正規化で効く。$x=0\to0$、$x\to1\to1$ で、大きい輝度ほど増分が緩やかになりハイライトが飽和しにくい。`stretchFactor` が大きいほど暗部の持ち上がりが強い（既定 10、範囲 1〜50）。

## Histogram Stretch

ヒストグラム領域 $[b,w]$ を出力 $[0,1]$ に線形再マッピングし、続けてガンマを掛ける。

$$
g(n)=n^{\,1/\gamma},\qquad n=\frac{x-b}{w-b}
$$

$\gamma=1$ で純粋なリニアストレッチ（Levels Adjustment）、$\gamma>1$ で中間調が明るくなる。範囲外は 0 / 1 にクリップされる。

## 局所コントラスト（CLAHE）

setiastrosuitepro `clahe.py` を参考にした**輝度専用**CLAHE。処理は RGB に直接触れず、輝度の局所的な増減分を RGB へ均等に足し戻すため色相が動きにくい。

1. 画像を `claheTileCount`（2〜16、既定 8）×同数のタイルに分割し、タイルごとに輝度ヒストグラム（256 bin）を作る。
2. 各binを `claheClipLimit`（既定 3.0）で頭打ちし、超過分を全binへ再配分して（それでも残れば残差を均等加算）、CDF を 0〜1 に正規化してタイルLUTを作る。
3. 各画素は周囲4タイルのLUT値を**双線形補間**で混合する（タイル境界での不連続を防ぐ）。
4. 元の輝度との差 $\Delta$ に `claheStrength`（0〜1、既定 0.7）を掛けて $RGB_{\mathrm{out}}=RGB+\Delta\cdot\alpha$（$\alpha$ はアルファ）とする。

強度 0 なら入力と同一の出力になる。

## 自動ストレッチ（自動MTF）

DeepSkyStacker `mtfstretch.cpp` と同じ発想で、画像の輝度サンプル（最大250,000個、[`luminanceSamples`](../Astrux/processing/StretchTransform.swift#L327) がプレマルチプライド値をアルファで除算して採取）から以下を推定する。

- **Black Point** $=\text{median}-2.5\times1.4826\times\mathrm{MAD}$（ロバストな背景レベル推定。$1.4826$ はMADを標準偏差に換算する係数）
- **Midtones** は「ストレッチ後の輝度中央値が目標（`autoTargetMedian`、既定 0.25）になる値」を閉形式 $m=n\,(1-t)/(n\,(1-2t)+t)$ で解く
- **White Point** は 1.0 のまま（ハイライトを伸ばさない）

サンプルが8個未満のときは既定値（$m=0.5, b=0, w=1$＝無変換）にフォールバックする。エディタの「自動推定」は [`StretchProcessor.estimatedParameters`](../Astrux/processing/StretchProcessor.swift) が最大512pxに縮小したリニア画像から上記を計算し、パラメータを更新するだけ（画像は置き換えない）。

## Display Stretch と Permanent Stretch

| 項目 | Display Stretch | Permanent Stretch |
|---|---|---|
| 用途 | プレビュー表示 | 画像データへの適用 |
| 元データ | 変更しない | 保持する（別画像として保存） |
| パラメータ変更 | 即時反映（プレビューは適用結果を表示） | 再処理（「ストレッチを適用」を再度押す） |
| 適用タイミング | スタッキング前後の表示 | 主にスタッキング後 |

どちらも同じ `StretchTransform` カーネルを使う。エディタでは手順8「ストレッチ」で適用すると `StretchProcessor.apply` がタイル分割（512pxタイル・64pxオーバーラップ、CLAHEのみタイル境界を跨いで双線形補間）で処理し、結果を sRGB 8bit TIFF として `stretched_image.tiff` に保存する。パラメータ（`stretchParameters`）と適用結果（`savedStretch`）はプロジェクト状態に記録され、再開時に復元される。手順9「画像の保存」はストレッチ済み画像を優先して書き出す。メモリ制約時は [`hasMemoryForOutput`](../Astrux/processing/StretchProcessor.swift) が256MBのヘッドルームを確保してから処理する。
