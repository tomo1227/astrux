# 星検出アルゴリズム詳細

星を検出する処理には、主系統の DoG(差分ガウシアン)検出と、位置合わせ専用の軽量な LoG 近似検出の2系統がある。この文書では、主系統の数式と実装箇所、計算量、採用しなかった方式を説明する。

対象実装:
- [StarDetectProcessor](../../Astrux/processing/star_detect.swift#L5)(主系統の本体)
- [ImageStackProcessor.detectStarsDoG](../../Astrux/ImageStackProcessor.swift#L26)(ラッパー)

フローチャート:
- [algorithm-flowcharts.md](../algorithm-flowcharts.md) の「2. 星検出(DoG)」

## 1. 主系統: DoG 検出

Step1 の星選択と、マスク生成に使う星リストを作る。

### 1.1 処理の流れ

```mermaid
flowchart LR
    A[CGImage] --> B["長辺を maxDimension へ縮小"]
    B --> C[BT.601 でグレー化]
    C --> D["2つの σ でガウシアンぼかし"]
    D --> E["DoG 応答 D = G₁ − G₂"]
    E --> F[閾値と SNR で候補を絞る]
    F --> G[エッジ拒否と prominence 判定]
    G --> H["3×3 厳密局所最大"]
    H --> I[明るさ順にソート]
    I --> J[NMS で近接重複を除去]
    J --> K["StarPoint 配列(元解像度座標)"]
```

### 1.2 検出解像度の制御

入力の CGImage は、長辺が `maxDimension` 以下になるまで縮小してから検出する。縮小率は

$$
s = \min\left(1, \frac{\text{maxDimension}}{\max(W, H)}\right)
$$

で決まる([makeGrayImage](../../Astrux/processing/star_detect.swift#L92) の L97-100)。検出はこの縮小画像上で行い、座標を最後に $1/s$ 倍して元の解像度へ戻す(L84-90)。

### 1.3 グレー化

縮小画像を sRGB の RGBA8 ビットマップに描画し、1画素ごとに BT.601 係数で輝度へ落とす(L129-146)。

$$
Y = 0.299R + 0.587G + 0.114B
$$

値は 0...1 に正規化する(255 で割る)。係数は Rust 実装の `to_luma8()` と同じものを使う(L134 のコメント)。

### 1.4 DoG 応答

ガウシアンぼかしを2つの標準偏差($\sigma_s = 1.0$、$\sigma_l = 2.2$)で行い、その差を取る。どちらの値も本番設定([detectStarsDoG](../../Astrux/processing/star_detect.swift#L53) の L64-65)による。

$$
D(x, y) = (G_{\sigma_s} * Y)(x, y) - (G_{\sigma_l} * Y)(x, y)
$$

[subtractRaw](../../Astrux/processing/star_detect.swift#L511) は vDSP の `vDSP_vsub` で差を計算するだけで、0 以下のクランプはしない。負の応答も後段の局所統計に使うためである。

ぼかしは [gaussianBlur](../../Astrux/processing/star_detect.swift#L433) で、vImage の `vImageConvolve_PlanarF` を横方向・縦方向に1回ずつ適用する(分離可能カーネル)。1次元カーネルは [gaussianKernel1D](../../Astrux/processing/star_detect.swift#L481) が半径 $\lceil 3\sigma \rceil$(最低 1)で作り、合計 1 に正規化する。

### 1.5 局所標準偏差

SNR 判定に使う DoG 応答の局所標準偏差を、積分画像で計算する([localStdMap](../../Astrux/processing/star_detect.swift#L381)、入力は DoG 応答そのもの、L315)。半径 $r = 3$ の窓について、

$$
\sigma_{loc}(x, y) = \sqrt{\frac{1}{|B|}\sum_{(u,v)\in B} D(u,v)^2 - \left(\frac{1}{|B|}\sum_{(u,v)\in B} D(u,v)\right)^2}
$$

ここで $B$ は中心 $(x,y)$ の $(2r+1) \times (2r+1)$ 窓を画像内にクリップした領域、$|B|$ はその画素数である。積分画像(値の累積と二乗値の累積)を先に構築しておくと、窓の合計は四隅の差分 [boxSum](../../Astrux/processing/star_detect.swift#L421) で $O(1)$ で取れる。

### 1.6 閾値と SNR

閾値は固定比で決める(L321)。

$$
T = \max\left(10^{-6},\ 0.03 \times \max D\right)
$$

各画素は、$D \ge T$ かつ SNR 条件

$$
\mathrm{SNR} = \frac{D(x,y)}{\sigma_{loc}(x,y) + 10^{-6}} \ge 2.8
$$

を満たす候補になる(L326-335)。SNR は明るさを局所ノイズで割った値で、暗い空の中の孤立した明点だけを残す。

### 1.7 エッジ拒否

Hessian 行列の主曲率比で、線状の応答を除外する([passesEdgeRejection](../../Astrux/processing/star_detect.swift#L581))。DoG の2次差分から Hessian を近似し、

$$
\mathrm{tr} = D_{xx} + D_{yy}, \qquad \det = D_{xx}D_{yy} - D_{xy}^2
$$

$$
\frac{\mathrm{tr}^2}{\det} \le \frac{(r+1)^2}{r} \quad (r = 8.0 のとき 10.125)
$$

等方性の高い点(星)はこの値が小さく、線状の応答は大きくなる。$\det \le 10^{-12}$ の点は棄却する。

### 1.8 prominence

候補の応答が、8近傍平均より十分明るいことを要求する([localProminence](../../Astrux/processing/star_detect.swift#L602)、判定は L336-337)。

$$
P(x,y) = D(x,y) - \frac{1}{8}\sum_{(u,v)\in\mathcal{N}_8(x,y)} D(u,v) \ge 0.6\,T
$$

係数 0.6 は [prominenceFactor](../../Astrux/processing/star_detect.swift#L71) の設定値である。

### 1.9 局所最大

3×3 の窓で厳密な局所最大だけを残す(L339-350)。

$$
D(x,y) > D(u,v) \quad \forall (u,v) \in \mathcal{N}_8(x,y)
$$

同値を含めて隣接画素以上があれば棄却するため、同じ明るさの連続ピークからは1点も残らない。

### 1.10 並べ替えと NMS

候補は明るさの降順にソートし(L371)、[nonMaximumSuppression](../../Astrux/processing/star_detect.swift#L854) で近接する重複を除去する。既に採用した星との距離が

$$
\sqrt{(x_i - x_j)^2 + (y_i - y_j)^2} \le d_{min} \quad (d_{min} = 4.0\,\text{px})
$$

の候補は捨てる(判定は距離の2乗で行い、`minDistance` は最低 0.5px にクランプされる、L855-856)。降順ソート済みなので、残るのは近傍内で最も明るい点である。座標は最後に $1/s$ 倍して元解像度へ戻し、[StarPoint](../../Astrux/Models.swift#L303)(x, y, brightness) として返す。

### 1.11 計算量

$N$ を検出画像の画素数、$C$ を閾値通過後の候補数、$k$ をカーネル半径とする。

| 処理 | 計算量 | 実装 |
| --- | --- | --- |
| ぼかし2回 | $O(Nk)$(分離済み、vImage) | [gaussianBlur](../../Astrux/processing/star_detect.swift#L433) |
| 積分画像構築 | $O(N)$ | [localStdMap](../../Astrux/processing/star_detect.swift#L381) |
| 局所標準偏差 | $O(N)$(窓合計は $O(1)$) | 同上 |
| 主走査 | $O(N)$ | [detectStarsRustLike](../../Astrux/processing/star_detect.swift#L307) |
| ソート | $O(C \log C)$ | L371 |
| NMS | 最悪 $O(S^2)$($S$ は採用数) | [nonMaximumSuppression](../../Astrux/processing/star_detect.swift#L854) |

全体では $O(N + C \log C)$ で、$C \ll N$ なので画素数に対してほぼ線形である。空間計算量は $O(N)$(ぼかし2枚、DoG、積分画像2枚、局所標準偏差マップ、候補配列)。

## 2. 補助系統: LoG 近似検出(位置合わせ用)

位置合わせ(アライン)は参照フレームの星ペアだけが必要で、形状の正確さより速さと件数が重要になる。そのため主系統とは別に、ラプラシアンの近似的な軽量検出を使う([ImageStackProcessor.detectStars](../../Astrux/ImageStackProcessor.swift#L875))。

$$
L(x,y) = \max\left(4Y(x,y) - Y_N - Y_S - Y_E - Y_W,\ 0\right)
$$

4近傍ラプラシアンで星芯の凸部を捉える。計算は L905-914 で、0 未満の応答は 0 に丸める。

### 2.1 前処理

- [colorControls](../../Astrux/ImageStackProcessor.swift#L879) で彩度を 0 にしてから、半径 1.2 のガウシアンぼかしで粒状ノイズを抑える(L879-885)
- 輝度は BT.709 係数 $Y = 0.2126R + 0.7152G + 0.0722B$ で計算する(L894-899)

### 2.2 閾値と採択

マスク領域内の統計から閾値を決める。

$$
T_L = \mu_L + 2.2\,\sigma_L
$$

$\mu_L$、$\sigma_L$ はマスク内画素の平均と標準偏差である(L916-926)。$L \ge T_L$ かつ 3×3 の厳密な局所最大である点を採用する(L937-951)。同値が並んだときは上・左を優先して片側だけを残すタイブレークになっている。採用後、左右と上下の隣接値からサブピクセルのずれを見積もって座標に加える([peakOffset](../../Astrux/ImageStackProcessor.swift#L993)、L950-953)。

### 2.3 星の選び方

マスク(extent)が指定されていないときは、明るさ上位 80 点を返す(L962)。指定されているときは、[spatiallyDistributedStars](../../Astrux/ImageStackProcessor.swift#L967) が画像を 6×4 の 24 セルに分け、各セルから最大 6 点(呼び出し側は星数上限から `max(6, (limit+23)/24)` を設定する、L696)を取って空間的に分散させた星を使う。アラインの対応点候補はこの配列か、ユーザーが選択した星から作られる(L710-715)。

## 3. 本番未使用の旧経路(legacy blob 検出)

`NativeDoGStarDetector` には、本番設定では使われない旧方式が残っている([detectStars](../../Astrux/processing/star_detect.swift#L263))。設定の `useRustLikeDetector` が `true` に固定されているため([detectStarsDoG](../../Astrux/processing/star_detect.swift#L53) の L66)、通常の実行ではこの経路に入らない。

旧経路は DoG 応答を 2 値化して連結成分(8近傍、union-find)にまとめ、成分ごとに面積・円形度・FWHM・ピーク比を計測してから採択する。数式は次のとおり。

動的しきい値:

$$
T = \mu_D + k\sigma_D
$$

$\mu_D$、$\sigma_D$ は DoG 応答全体の平均と標準偏差、$k$ は `thresholdSigma`(この関数の既定は 2.4、L218)である(L272-273)。初回で 0 件なら、比率 1.0、0.82、0.68 と段階的に緩めて再試行する(L280-282)。ホットピクセル除外の条件は([isHotPixel](../../Astrux/processing/star_detect.swift#L559)):

$$
(c > T_{hot}) \land (m_n < 0.22c) \land (c > 4\mu_n) \land (c > 1.3\,T_{hot})
$$

ここで $c$ は中心値、$\mu_n$ と $m_n$ は 8 近傍の平均と最大、$T_{hot} = \mu + 7.0\sigma$ は入力画像全体の統計である。円形度と FWHM:

$$
\mathrm{Circ}_m = \frac{4\pi A_m}{P_m^2}, \qquad
\mathrm{FWHM}_m = 2\sqrt{2\ln 2}\,\sigma_m \approx 2.3548\,\sigma_m
$$

$A_m$ は面積、$P_m$ は境界画素数で近似した周長、$\sigma_m$ は重み付き二次モーメントから求める(L780-788)。これらの形状フィルタは、主系統が線状応答を Hessian で棄却する方式に置き換わったため本番では使っていない。

## 4. 感度と検出解像度

Step1 の「感度」スライダーは、検出解像度(長辺の最大画素数 `maxDimension`)だけを動かす。閾値や $\sigma$、SNR の値は感度に連動しない。

- 変換: 感度 $p$%(1〜100)は $\text{maxDimension} = \lfloor W_{long} \times p / 100 + 0.5 \rfloor$(丸め)になる([maxDimension(forPercentage:)](../../Astrux/processing/star_detect.swift#L10))
- 逆変換: [percentage(forMaxDimension:)](../../Astrux/processing/star_detect.swift#L6)(1〜100 にクランプ)
- UI の既定値: macOS は 70%、iOS は 1536px を感度%へ換算([defaultStarDetectionPercentage](../../Astrux/ContentView.swift#L353))
- 検出の呼び出し: [ContentView](../../Astrux/ContentView.swift#L1691) が感度%から `maxDimension` を決め、検証のうえ [ImageStackProcessor.detectStarsDoG](../../Astrux/ImageStackProcessor.swift#L26) に渡す(L1694-1706)
- 検出前に、メモリ見積もりで拒否する([validateResolution](../../Astrux/processing/star_detect.swift#L34)): 検出画素数が 1.6 億を超えるとき、または必要メモリ(検出画素数×64バイト+元画像画素数×4バイト+256MiB)が利用可能量を超えるとエラーにする(L43-50)

解像度を上げるほど小さな暗い星が検出でき、下げると明るい星だけになる。SNR 条件は縮小画像上で評価されるため、解像度が検出感度を決める仕組みである。

## 5. 星選択の Undo/Redo

検出結果はスナップショット(星配列と検出時の `maxDimension`)ごと履歴に積む([pushStarSelectionUndoSnapshotIfNeeded](../../Astrux/ContentView.swift#L1627))。星のオン/オフ、全解除、再検出がスナップショットを作り、undo で前回の検出結果まで戻れる([undoStarSelection](../../Astrux/ContentView.swift#L1640))。履歴上限を超えると古いものから削り、新しい操作では redo 履歴を空にする。

## 6. 不採用アルゴリズムと理由

1. 単純しきい値のピーク検出のみ
   - 形状や SNR の拘束がなく、粒状ノイズの誤検出が増える。主系統は SNR 2.8、エッジ拒否、prominence、局所最大の4段構えでこれを防ぐ。
2. 連結成分 + 形状フィルタ(legacy blob)
   - 円形度・FWHM・ピーク比で品質を制御できる一方、成分計測の実装が重く、主系統で置き換えた。本番設定では呼ばれない(§3)。
3. CI カーネルの DoG のみ
   - CIFilter 経由では中間バッファの中身を検査できず、SNR やエッジ拒否のような画素単位の後段フィルタを組めない。内製の vImage+vDSP パイプラインを選んだ。
4. OpenCV 依存
   - iOS/macOS 単体で完結させる方針上、Accelerate(vImage/vDSP)での内製を優先した。
5. 下部除外の常時有効化
   - 画像下部を除外すると地平線近傍の星が失われる。旧経路から受け継いだ `bottomExclusionRatio` の判定が主走査にもあるが(L354-356)、本番設定では 0 に固定して無効化している(L78)。

## 7. 既知の限界

- 地平線近傍の強い人工光は、局所的に高い SNR を満たすため誤検出の余地がある。除去は地上マスクと合成側の役割にしている。
- 主系統は星像の形状(FWHM)を計測しない。楕円に潰れた星像も円形と同じ基準で採用される。
- PSF を当てはめる厳密なフィットは未実装で、必要な場合は [PSF推定](./psf-estimation.md) の実装を使う。
