# トーンストレッチアルゴリズム詳細

Linear スタックを表示用の画像に変換する。6 種類の手法がどれも、保持している浮動小数点の Linear 画像を読み出して画素ごとの変換関数を適用するだけで、変換元は常に Linear のまま保たれる。局所コントラスト(アンシャープマスク)だけが補助として加わる。

対象実装:
- [ImageStretchProcessor.swift](../../Astrux/processing/ImageStretchProcessor.swift#L1)
- [LinearStackImage.swift](../../Astrux/processing/LinearStackImage.swift#L1)
- [ContentView.swift](../../Astrux/ContentView.swift#L3383)

フローチャート:
- [../algorithm-flowcharts.md](../algorithm-flowcharts.md) には独立した節はない。合成の後段の工程は [stack.md](./stack.md) の工程表を参照。

## 1. Linear スタックの保持

スタック結果は RGBA float32(`.RGBAf`、16 bytes/pixel)の拡張 Linear sRGB として保持する。half-float は11ビット精度なので、明るい画像を何百枚も重ねると、丸めの段差が残ったノイズに近づくためである。空きメモリが足りないときだけ half-float(8 bytes/pixel)にする。精度は画素データの大きさから判別するので、以前のプロジェクトが保存した half-float のファイルもそのまま読める。変換結果も同じ精度で計算する([LinearStackImage.swift](../../Astrux/processing/LinearStackImage.swift#L1)、実装は L1-30)。表示用の sRGB プレビューとは別にキャッシュされる。ストレッチは必ずこの保持したソースを読むため、手法を変えても、繰り返し適用しても、以前の 8 ビット結果を再ストレッチすることはない。

## 2. 処理の流れ

```mermaid
flowchart LR
    A[Linear スタック] --> B{手法}
    B -- mtf / asinh / histogram --> C[transfer で画素ごと変換]
    B -- blanshan* --> D[チャンネル統計を測定]
    D --> E[blanshanTransfer 2 段 MTF]
    B -- localContrast --> F[CIUnsharpMask]
    C --> G[premultiply+クランプ]
    E --> G
    F --> G
    G --> H[sRGB 16bit 表示画像]
```

エントリポイントは [apply](../../Astrux/processing/ImageStretchProcessor.swift#L93) だ(実装は L93-121)。`@concurrent` でメインアクターの外で動き(L94)、blanshan 系は [applyBlanshan](../../Astrux/processing/ImageStretchProcessor.swift#L216)、localContrast は [applyLocalContrast](../../Astrux/processing/ImageStretchProcessor.swift#L351)、それ以外は [histogramBounds](../../Astrux/processing/ImageStretchProcessor.swift#L314)(histogram のみ)と [transferPixels](../../Astrux/processing/ImageStretchProcessor.swift#L391) に分岐する。メモリの予約量は手法で変わる: localContrast は 20 bytes/pixel、それ以外は 12 bytes/pixel で、+128MiB を上乗せして availableBytes と比べ、足りなければ insufficientMemory で失敗する(L96-104)。

## 3. 変換関数

MTF・Asinh・Histogram は RGB チャンネルごとに独立に適用する([transfer](../../Astrux/processing/ImageStretchProcessor.swift#L153)、実装は L153-179)。

### 3.1 MTF(中間調変換)

中間調パラメータ $m$ は 0.001...0.999 にクランプする(L155-158):

$$
\mathrm{MTF}(x,\ m)=\frac{(m-1)\,x}{(2m-1)\,x-m}
$$

$m<0.5$ でシャドウが持ち上がる。分母が 0 になる入力は入力値をそのまま返す(L163-165)。

### 3.2 Asinh

強度 $a$ は 0.001...100 にクランプする(L169-171):

$$
\mathrm{Asinh}(x,\ a)=\frac{\operatorname{asinh}(a\,x)}{\operatorname{asinh}(a)}
$$

0 と白を固定したまま、シャドウ側の値を持ち上げる。

### 3.3 ヒストグラム変換

0〜1のhalf-floatが取りうる値ごとに1つの段（15,361段）を持つ輝度ヒストグラムを、有限かつ非透明な画素から作り([channelHistograms](../../Astrux/processing/ImageStretchProcessor.swift#L276)、実装は L276-299)、黒点と白点に対応する累積パーセンタイルを選ぶ([histogramBounds](../../Astrux/processing/ImageStretchProcessor.swift#L314)、実装は L314-349)。輝度は premultiply 前の BT.709 で測る(L318-322):

$$
Y = 0.2126R + 0.7152G + 0.0722B
$$

黒点と白点のターゲット累積は(L324-326):

$$
t_{\mathrm{black}} = (N-1)\cdot\mathrm{clamp}(b,\ 0,\ 0.49),\qquad
t_{\mathrm{white}} = (N-1)\cdot\mathrm{clamp}(w,\ 0.51,\ 1)
$$

$N$ はサンプル数、$b$=blackPoint(既定 0.001)、$w$=whitePoint(既定 0.999)。選んだ区間を 0...1 に線形写像する(L329-344):

$$
\mathrm{Hist}(x) = \frac{x - Y_{\mathrm{black}}}{Y_{\mathrm{white}} - Y_{\mathrm{black}}}
$$

$Y_{\mathrm{white}} > Y_{\mathrm{black}}$ でないときは変換しない(guard)。ヒストグラムが平坦な場合は黒を黒に、非ゼロの平坦入力を白に写す。

### 3.4 局所コントラスト

[applyLocalContrast](../../Astrux/processing/ImageStretchProcessor.swift#L351) は Core Image の unsharp mask を使う(実装は L351-389)。radius は 0.1...64、amount は 0...2 にクランプする。これはエッジの強調であり、局所ヒストグラム均等化(CLAHE)ではない。

### 3.5 Blanshan linked / unlinked

ロバストな背景推定に基づく 2 段 MTF だ。チャンネル統計は [channelStatistics](../../Astrux/processing/ImageStretchProcessor.swift#L260) が 2 パスのヒストグラムで測る(実装は L260-274)。値のヒストグラムから中央値を、次に偏差のヒストグラムから MAD を求める。段は 3.3 と同じくhalf-floatの値ごとに取る。段の幅は値に比例して1/1024以下なので、暗い画像でも粗くならない。メモリ使用量は画像サイズによらない。

[blanshanTransfer](../../Astrux/processing/ImageStretchProcessor.swift#L181) の黒点は(実装は L181-214):

$$
\mathrm{black} = \mathrm{clamp}\left(\mathrm{median} - \mathrm{clip}\times1.4826\times\mathrm{MAD},\ 0,\ 1\right)
$$

clip は 0...10 にクランプする(L184-186)。画素は黒点で正規化する(L188-189):

$$
u = \max\left(0,\ \frac{x-\mathrm{black}}{1-\mathrm{black}}\right)
$$

画素と同じ正規化をした中央値 $m_0=\max(0,\ (\mathrm{channelMedian}-\mathrm{black})/(1-\mathrm{black}))$ が、変換後のターゲット背景(既定 0.2、0.01...0.49 にクランプ)へ向くように、2 段の MTF を組む(L193-206)。第 1 段はチャンネル中央値をターゲットへ、第 2 段は画素 $u$ を中間調 $m$ へ写す:

$$
\mathrm{Blanshan}(u) = \mathrm{MTF}\left(\mathrm{MTF}(m_0,\ e),\ \mathrm{MTF}(u,\ e)\right),\qquad
e=\min\left(1,\ \frac{1}{\mathrm{curve}}\right)
$$

curve が1のとき、背景の中央値はターゲット背景に一致する。

ターゲット背景は線形の光量で、画面には sRGB 符号化した値が出る。既定の 0.2 は表示では 0.48 になる。数値と見た目が食い違わないよう、UI の「背景の明るさ（表示）」は符号化後の値を 10〜70% で示し、線形値へ逆変換して保存する(`blanshanDisplayBackground`)。PixInsight の STF などの背景目標も表示される値なので、同じ数値で比べられる。計算式と保存する値は線形のままなので、以前のプロジェクトの結果は変わらない。

curve は 1...4 にクランプし、大きいほどハイライトを圧縮する。1より大きいと背景もターゲットより暗くなる。正規化後の中央値が $m_0$ のとき、この関数形で到達できる背景は $m_0^{1-e}$ までで、暗い画像では補正しても届かないためである。linked は 3 チャンネルの中央値と MAD の平均で共通の黒点を作り([applyBlanshan](../../Astrux/processing/ImageStretchProcessor.swift#L216) L217-224)、unlinked はチャンネルごとに黒点を作る。どちらも元の Linear スタックは保持する。

### 3.6 前後処理

[transferPixels](../../Astrux/processing/ImageStretchProcessor.swift#L391) と [applyBlanshan](../../Astrux/processing/ImageStretchProcessor.swift#L216) は、変換の前に unpremultiply、後に premultiply してアルファを保つ(L391-420、L226-247)。[readHalf](../../Astrux/processing/ImageStretchProcessor.swift#L434) は非有限を 0 に読み替え、[writeHalf](../../Astrux/processing/ImageStretchProcessor.swift#L446) は 0...1 にクランプして書き込む。最終的な表示画像は sRGB RGBA8 で、[makeDisplayImage](../../Astrux/processing/ImageStretchProcessor.swift#L422) が新規 CIContext(cacheIntermediates: false)で変換する(実装は L422-432)。macOS と iOS で同じ経路だ。

## 4. UI と恒久適用

手法は [StretchMethod](../../Astrux/processing/ImageStretchProcessor.swift#L8) の 6 種(mtf / asinh / histogram / localContrast / blanshanLinked / blanshanUnlinked、実装は L8-28)。パラメータの既定値は [StretchParameters](../../Astrux/processing/ImageStretchProcessor.swift#L30) にある(実装は L30-40)。

| パラメータ | 既定値 |
|---|---|
| midtones | 0.25 |
| asinhStrength | 10 |
| blackPoint / whitePoint | 0.001 / 0.999 |
| localContrastAmount / Radius | 0.6 / 4 |
| blanshanTargetBackground | 0.2(線形。表示では 48%) |
| blanshanCurve | 1 |
| blanshanClip | 2.8 |

- 自動ストレッチ: ソース写真のステップの AutoStretch スイッチ。[autoStretch](../../Astrux/processing/ImageStretchProcessor.swift#L123) は表示プレビューのみを最大辺 2048 に間引いて実行する(実装は L123-151)。取り込んだ画像データ自体は変わらない。
- 恒久ストレッチ: スタック完了後に使う。プレビューは [applyStretch](../../Astrux/ContentView.swift#L3383) が生成し(実装は L3383-3408)、適用後は補正・ノイズ除去・鮮鋭化の出力をすべて無効化して persist する。Linear のスタックはキャッシュに残り、パラメータ変更やプロジェクトの再オープン時に再利用される。[resetStretch](../../Astrux/ContentView.swift#L3410) は mtf+既定パラメータへ戻す(実装は L3410-3416)。

linked/unlinked の背景推定とカーブ調整の考え方は、[ストレッチ方法](https://tarkungh.net/%E3%82%B9%E3%83%88%E3%83%AC%E3%83%83%E3%83%81%E6%96%B9%E6%B3%95/) を参考にした。

## 5. 計算量

画素数を $P$ とする。

| 処理 | 計算量 | 実装 |
|---|---|---|
| transfer(画素ごと) | O(P) | [transferPixels](../../Astrux/processing/ImageStretchProcessor.swift#L391) |
| ヒストグラム構築 | O(P) | [channelHistograms](../../Astrux/processing/ImageStretchProcessor.swift#L276) |
| Blanshan 統計(2 パス) | O(P) | [channelStatistics](../../Astrux/processing/ImageStretchProcessor.swift#L260) |
| Blanshan 適用 | O(P) | [applyBlanshan](../../Astrux/processing/ImageStretchProcessor.swift#L216) |
| 局所コントラスト | O(P×radius²) 相当(CI 最適化あり) | [applyLocalContrast](../../Astrux/processing/ImageStretchProcessor.swift#L351) |
| 表示変換 | O(P) | [makeDisplayImage](../../Astrux/processing/ImageStretchProcessor.swift#L422) |

すべての手法が画素数に線形で、ヒストグラムの段数は 15,361 で固定のため統計の空間計算量は O(1) だ。空間計算量は入出力と中間バッファで O(P)、メモリ予約は 12〜20 bytes/pixel+128MiB を要求する(§2)。

## 6. 不採用アルゴリズムと理由

1. ストレッチ結果の再ストレッチ
   - 変換のたびに量子化誤差が積み重なる。浮動小数点の Linear を常に保持し、表示画像を変換元にしない(§1)。
2. CLAHE(適応的局所ヒストグラム均等化)
   - 局所コントラストはエッジ強調で代替した。CLAHE は星空でノイズを増幅しやすい。
3. ストレッチ結果のキャッシュを変換元にする方式
   - Linear 保持の前提を壊すため採用しない。
