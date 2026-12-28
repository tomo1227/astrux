# スタックアルゴリズムの監査

> 監査日: 2026-12-28。対象は `25a431e` のコード。本番コードは変更していない。

各方式の計算は、ほぼ説明どおりに実装されている。問題は、方式と枚数・係数の組み合わせにある。既定のk=2.5では、σクリップ系は外れ値1枚を除くのに6〜8枚を必要とする(A06)。Linear Fitは枚数が増えるほど正常な画素を捨てる(A11)。背景の色が撮影中に変わると、正規化が色の差を残す(A04)。

## 1. 方式ごとの結果

記号は、N=有効なコマ数、x₍ᵢ₎=順位iの値、m=中央値、s=標準偏差。計算量は1画素・1チャンネルあたり。逐次型のメモリは枚数に依存せず、標本型はN枚分のタイルを保持する。

| 方式 | 定義と実装 | 統計の仮定と外れ値への耐性 | 計算量・メモリ | 判定 |
| --- | --- | --- | --- | --- |
| Mean | Σx/N。一致 | 独立・同分散なら最良。外れ値1枚で結果が動く | O(N)・逐次 | 維持 |
| Weighted Mean | Σwx/Σw。0以下と非有限の重みは拒否 | 最良の重みは1/σ²。外れ値への耐性なし | O(N)・逐次 | A09 |
| Median | 線形補間の0.5分位。偶数枚は中央2値の平均 | 半数未満の外れ値に耐える。正規分布での効率は約0.64 | 平均O(N)・標本 | 維持 |
| Max | 最大値。一致 | 偏りは雑音と枚数で増える。ホットピクセルが残る | O(N)・逐次 | 維持(比較明の用途) |
| Min | 最小値。一致 | Maxと逆向きに偏る | O(N)・逐次 | 維持(特殊用途) |
| Sum | 有効画素の和。一致 | 平均と同じSNR。有効枚数が画素で違うと明るさも変わる | O(N)・逐次 | 維持。表示は1.0で飽和 |
| Percentile | (N−1)pを線形補間(Hyndman–Fanの型7)。一致 | p≠0.5では、雑音に比例して偏る | 平均O(N)・標本 | 維持 |
| Sigma Clip | \|x−m\|≤k·s、最大5回、残りの平均 | 正規分布。外れ値がsを膨らませる | O(N log N)・標本 | A06 |
| Kappa-Sigma | \|x−平均\|≤k·s、最大5回 | 同上。中心も外れ値に引かれる | O(N log N)・標本 | A06 |
| Percentile Clip | m−0.2\|m\|〜m+0.1\|m\|の平均、1回 | 雑音が信号に比べて十分小さい場合だけ妥当 | 平均O(N)・標本 | A10 |
| MAD Clip | \|x−m\|≤k·1.4826·MAD、最大5回 | 1.4826は正規分布での換算係数。少数枚で最も頑健 | O(N log N)・標本 | 維持。A23に注意 |
| Median Sigma | 外れた値をmに置き換え、全体の平均 | 正規分布。中心への置き換えで分散を小さめに見積もる | O(N log N)・標本 | A06 |
| Winsorized | 1.5sで丸めてsを反復推定(×1.134)、元の値を棄却 | 正規分布。N≥4で外れ値1枚を除けた | O(N log N)・標本 | 維持。少数枚の推奨候補 |
| Linear Fit | 値を**昇順に並べ**、順位への直線からの残差で棄却 | 一様に近い分布。正規分布の裾を外れ値とみなす | O(N log N)・標本 | A06、A11 |
| Generalized ESD | Rosnerの検定。α=0.05、最大N/5枚 | 正規分布。最後に有意だった段階を採用する | O(N log N)・標本 | 維持 |
| Min Horizon Noise | σクリップ後、順位15〜65%の平均。境界は広くぼかす | 対称分布で−0.27σ偏る | O(N log N)・標本 | A07 |
| Max Horizon Accuracy | 画素の統計は上と同一。境界は硬いマスク | 同上 | O(N log N)・標本 | A07 |
| Drizzle | Σ(重なり×重み×値)/Σ(重なり×重み)、ドロップ幅0.8 | 移動量が十分に散っている必要がある。棄却はしない | O(25N)・逐次 | 維持 |

Linear Fitは時間方向の直線を当てる方式ではない。前回監査の「背景輝度の線形ドリフトに対応する」という説明は、ソート済みの値を渡すコードと合わない。

## 2. 正常なデータで失うノイズ低減

平均0.1、σ=0.01の正規雑音、k=2.5。効率は (σ²/N)/分散 で、1.0が単純平均と同じノイズ低減を表す。各条件は61,440標本なので、効率の標準誤差は約0.6%である。

| 方式 | N=5 | N=10 | N=20 | N=50 | N=100 | バイアス/σ(N=20) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mean | 1.00 | 0.99 | 0.99 | 0.99 | 1.00 | 0.00 |
| Median | 0.70 | 0.72 | 0.67 | 0.65 | 0.65 | 0.00 |
| Sigma Clip | 1.00 | 0.92 | 0.89 | 0.86 | 0.86 | 0.00 |
| Kappa-Sigma | 1.00 | 0.97 | 0.93 | 0.89 | 0.88 | 0.00 |
| Percentile Clip | 0.62 | 0.61 | 0.59 | 0.58 | 0.58 | **−0.22** |
| MAD Clip | 0.70 | 0.73 | 0.75 | 0.82 | 0.86 | 0.00 |
| Median Sigma | 1.00 | 0.95 | 0.91 | 0.87 | 0.87 | 0.00 |
| Winsorized | 0.86 | 0.84 | 0.84 | 0.86 | 0.87 | 0.00 |
| Linear Fit | 1.00 | 0.84 | 0.68 | 0.50 | **0.42** | 0.00 |
| Generalized ESD | 0.96 | 0.93 | 0.96 | 0.97 | 0.99 | 0.00 |
| 地平線用2方式 | 0.87 | 0.79 | 0.75 | 0.73 | 0.73 | **−0.26** |

N=5で効率が1.00の方式は、棄却が働いていないことに注意する。

光子数が少ないPoisson分布では、対称な棄却も暗い側へ偏る。平均5電子・20枚で、σクリップ−0.04σ、MAD−0.06σ、GESD−0.02σだった。分布が右に歪んでいるためで、平均100電子では−0.01σ前後まで小さくなる。

## 3. 外れ値を除ける最少枚数

80σの外れ値を入れ、残差がほぼ0になった最少の枚数を示す。

| 方式 | k=2.5、1枚 | k=2.5、2枚 | k=3、1枚 | k=3、2枚 |
| --- | ---: | ---: | ---: | ---: |
| Sigma Clip | 6 | 11 | 9 | 16 |
| Kappa-Sigma | 8 | 15 | 11 | 21 |
| Median Sigma | 7 | 12 | 10 | 20 |
| Linear Fit | 8 | 15 | 9 | 20 |
| Winsorized | 4 | 5 | 4 | 6 |
| MAD Clip | 3 | 5 | 3 | 5 |
| Generalized ESD | 5 | 10 | 5 | 10 |

2枚の列は、16枚と20枚の間、12枚と14枚の間を測っていないので、その範囲では測定点のうち最小の枚数を示す。ESDはkを使わず、最大N/5枚という上限で決まる。

外れ値1枚の極限は次式になる。SymPyの結果とコードの実測が一致した。

$$z_{\text{中央値, 母SD}}=\frac{N}{\sqrt{N-1}},\qquad z_{\text{平均, 母SD}}=\sqrt{N-1},\qquad z_{\text{中央値, 標本SD}}=\sqrt N$$

前回監査は「N≤7」「N≤9または10」という限界を示していたが、これはk=3の値である。アプリの既定はk=2.5、プリセットは2.2〜2.6なので、実際の限界はそれより少ない枚数になる。

## 4. 合成画像での比較

1536×1024、FWHM 2.4pxの星260個に、光子雑音・読み出し雑音・ホットピクセル・デッドピクセル・宇宙線・流星・3枚にまたがる衛星を加え、`buildStackedImage` を通した。

| 方式/補間 | RMSE(15枚) | 背景RMS | FWHM | フラックス誤差 | 微光星フラックス比 | RMSE(6枚) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mean/既定 | 1.81e-3 | 5.87e-4 | 2.69 | −4.2% | 1.00±0.20 | 3.48e-3 |
| Median/既定 | 9.23e-4 | 6.77e-4 | 2.64 | −4.6% | 1.00±0.14 | **1.23e-3** |
| Sigma Clip/既定 | 8.30e-4 | 5.94e-4 | 2.63 | −4.3% | 0.98±0.13 | 1.50e-3 |
| Kappa-Sigma/既定 | 8.16e-4 | 5.86e-4 | 2.63 | −4.2% | 0.97±0.11 | 3.48e-3 |
| MAD Clip/既定 | 8.84e-4 | 6.32e-4 | 2.63 | −4.5% | 0.99±0.14 | 1.25e-3 |
| Median Sigma/既定 | 8.32e-4 | 5.88e-4 | 2.63 | −4.4% | 0.98±0.12 | 3.48e-3 |
| Winsorized/既定 | 8.49e-4 | 6.06e-4 | 2.63 | −4.3% | 0.98±0.13 | 1.31e-3 |
| Linear Fit/既定 | 8.72e-4 | 6.37e-4 | 2.63 | −4.3% | 0.97±0.15 | 3.48e-3 |
| Generalized ESD/既定 | 8.18e-4 | 5.85e-4 | 2.63 | −4.2% | 0.98±0.12 | 1.56e-3 |
| Percentile Clip/既定 | 9.78e-4 | 6.47e-4 | 2.63 | −4.9% | 0.96±0.15 | 1.31e-3 |
| Min Horizon Noise/既定 | 1.14e-3 | 6.39e-4 | 2.63 | −5.6% | 0.97±0.13 | 1.62e-3 |
| Sigma Clip/Bicubic | **7.69e-4** | 7.18e-4 | 2.53 | −0.05% | 0.98±0.14 | 1.68e-3 |
| Sigma Clip/Lanczos-3 | 8.32e-4 | 7.88e-4 | 2.49 | −0.06% | 0.98±0.15 | 1.89e-3 |

正解画像のFWHMは2.50px。乱数の種は1つなので、方式間の数%の差に優劣はつけられない。フラックスの−4%は統計方式ではなく既定の補間(A01)による。PSNR、SSIM、MAE、重心誤差、残存アーティファクト率、時間、メモリは [results/e2e_out.txt](./verification/results/e2e_out.txt) にある。

## 5. 他ソフトとの比較

| 項目 | Astrux | Siril 1.4.0(ソースで確認) | Astropy 8.0.3(シグネチャで確認) |
| --- | --- | --- | --- |
| σクリップの中心とσ | 中央値、÷N、最大5回 | 中央値、標準偏差、変化がなくなるまで | 中央値、`std`(÷N)、最大5回 |
| 棄却の下限 | 残り3枚から計算、1枚まで棄却可 | 残りが4枚になった時点で棄却を止める | なし |
| MADの尺度 | 1.4826倍 | MADそのまま | `mad_std` を選べば1.4826倍 |
| Percentile Clip | 同じ式。幅は0.2/0.1に固定 | 同じ式。幅は利用者が指定 | なし |
| Linear Fit | 同じ計算。k=2.5を共用 | 同じ計算。専用の既定5.0 | なし |
| 正規化 | 輝度の加算だけ | チャンネル別の加算+尺度が既定 | なし |
| 雑音の重み | 1/σ相当(psfSignal) | 1/(尺度²·σ²) | なし |

Percentile Clipの式はSirilと同じなので、前回監査の「数学的に誤っている」を「統計的に不適切」へ改めた。Median Sigmaについても、前回の「置き換えた外れ値が1/Nの重みで残る」という説明は誤りである。置き換えた後の値は中央値なので残差は残らず、失敗の原因はA06の下限枚数にある。

Sequatorはソースが公開されていないため、統計処理は比較していない。

## 6. 指摘

### A04 背景正規化が輝度の加算補正だけで、色と透過率の変化を扱わない

| 項目 | 内容 |
| --- | --- |
| 対象 | `StackBackgroundNormalizer.normalize`([StackBackgroundNormalizer.swift:57](../../Astrux/processing/StackBackgroundNormalizer.swift#L57)) |
| 問題 | BT.709輝度の中央値差を1つ求め、RGBへ同じ値を加えている。チャンネル別の差も、倍率の差も補正しない |
| 根拠 | RGBのかぶりを (0.020, 0.008, 0) にすると、補正後に (+0.010, −0.002, −0.010) が残る。0.2126·0.010−0.7152·0.002−0.0722·0.010≈0 となり、輝度だけがそろう |
| 影響 | 薄明・月・光害で色が変わる系列で、σクリップの分散が膨らみ、結果に色かぶりが出る。15枚の合成では背景の5%前後が残った。透過率0.7のコマが8枚中2枚あると、星のピークは0.35の正解に対し0.327 |
| 改善案 | チャンネル別に位置と尺度を推定し、x' = s·x + o で基準にそろえる。尺度は対応星のフラックス比で推定する |
| 代替案 | Sirilのadditive with scalingと同じく、背景の位置とロバスト尺度から求める。ただし背景雑音の尺度は透過率と一致するとは限らない |
| 検証方法 | `verification/stack_stats.py weights`、`e2e.py 15 clean_drift` |
| 優先度 | High |
| 確信度 | High |
| 分類 | 画質改善の余地がある |

### A06 σを使う方式は、枚数が少ないと外れ値を1枚も除けない

| 項目 | 内容 |
| --- | --- |
| 対象 | `sigmaClipped`([StackPixelCombiner.swift:492](../../Astrux/processing/StackPixelCombiner.swift#L492))、`medianSigmaMean`、`linearFitMean`([StackRejection.swift:27](../../Astrux/processing/StackRejection.swift#L27)) |
| 問題 | 外れ値自身がσを膨らませるため、下限の枚数未満では棄却が起きない。UIは既定k=2.5のまま警告なしで選べる |
| 根拠 | 外れ値1枚の極限で、偏差/σの上限は n/√(n−1)(中央値中心・母SD)、√(n−1)(平均中心・母SD)、√n(中央値中心・標本SD)。k=2.5での下限は6、8、7枚で、本番コードの実測と一致した |
| 影響 | 6枚の合成で、Kappa-Sigma・Median Sigma・Linear FitのRMSEは単純平均と同じ3.5e-3。MADは1.25e-3だった |
| 改善案 | 枚数とkから棄却可能かを計算し、不可能な組み合わせでは画面で知らせてMADかWinsorizedを勧める |
| 代替案 | leave-one-outのσで判定する。計算量は増えるが、選んだ方式のまま少数枚に対応できる |
| 検証方法 | `verification/stack_stats.py blind`。N=3〜21で棄却の有無を固定するテストを追加する |
| 優先度 | High |
| 確信度 | High |
| 分類 | 統計的に不適切 |

### A07 地平線用の2方式は背景を約0.27σ暗くする

| 項目 | 内容 |
| --- | --- |
| 対象 | `horizonTrimmedMean`([StackPixelCombiner.swift:511](../../Astrux/processing/StackPixelCombiner.swift#L511)) |
| 問題 | 順位15〜65%の平均を取るので、対称な分布でも中心より低い値になる |
| 根拠 | 正規分布の期待値は (φ(z₀.₁₅)−φ(z₀.₆₅))/0.5 = −0.274σ。実測は−0.26〜−0.27σ。効率は0.73(N=100) |
| 影響 | 雑音の大きい画素ほど暗くなる。星のフラックスは15枚で−5.6%、6枚で−13.1%(同条件の既定補間の損失を含む)。画素の統計処理は2方式で完全に同じで、違いは境界の扱いだけ |
| 改善案 | 順位25〜75%などの対称なトリムにする。飛行機や雲を避けて暗い側を選ぶ意図なら、その偏りを説明に書く |
| 代替案 | 通常のσクリップを使い、境界処理だけを独立した設定にする |
| 検証方法 | `verification/stack_stats.py gauss` |
| 優先度 | Medium |
| 確信度 | High |
| 分類 | 統計的に不適切 |

### A09 重みが分散の逆数に比例していない

| 項目 | 内容 |
| --- | --- |
| 対象 | `StackFrameQuality.weight`([StackFrameQuality.swift:114](../../Astrux/processing/StackFrameQuality.swift#L114))、背景差の重み([StackBackgroundNormalizer.swift:65](../../Astrux/processing/StackBackgroundNormalizer.swift#L65)) |
| 問題 | psfSignalは 1/σ に比例する。weightedMeanでは、さらに 1/(1+2.2\|Δ背景\|/背景) を掛け、基準画像の重みは常に1になる |
| 根拠 | 独立な雑音での最小分散の重みは 1/σ²。雑音比1:4の実測で、効率は等重み0.22、1/σで0.73、1/σ²で0.99 |
| 影響 | 雑音の違うコマが混ざると、ノイズ低減が理論より小さい。背景差は雑音そのものではないので、補正済みのコマを余分に軽くする場合がある |
| 改善案 | 正規化後の背景雑音σ̂と信号の倍率sから w ∝ (s/σ̂)² とする。psfSignalは2乗すれば同じ次数になる |
| 代替案 | 現行の重みを「星像優先」として残し、雑音最適の重みを追加する |
| 検証方法 | `verification/stack_stats.py weights` |
| 優先度 | Medium |
| 確信度 | High |
| 分類 | 統計的に不適切 |

### A10 Percentile Clip Meanの固定幅が非対称で、暗く偏る

| 項目 | 内容 |
| --- | --- |
| 対象 | `percentileMean`([StackRejection.swift:4](../../Astrux/processing/StackRejection.swift#L4))と `percentileClipMeanBySelection` |
| 問題 | 中央値の−20%/+10%に固定され、利用者が変えられない |
| 根拠 | 背景がσの5〜10倍のとき、バイアス−0.19〜−0.22σ、効率0.53〜0.59。50倍では−0.001σ |
| 影響 | 背景が暗く雑音の相対値が大きいコマで、少し暗くなり、ノイズ低減も弱い |
| 改善案 | 幅を利用者が設定できるようにし、既定を対称にする |
| 代替案 | 少数枚ではMADかWinsorizedを勧める |
| 検証方法 | `verification/stack_stats.py percentile` |
| 優先度 | Medium |
| 確信度 | High |
| 分類 | 統計的に不適切 |

### A11 Linear Fit Clipが共通のkを使い、枚数が多いほど捨てすぎる

| 項目 | 内容 |
| --- | --- |
| 対象 | `linearFitMean`([StackRejection.swift:58](../../Astrux/processing/StackRejection.swift#L58)) |
| 問題 | 判定尺度は残差の平均絶対偏差で、σとは大きさが違う。それでも他方式と同じkスライダー(既定2.5、上限4.0)を使う |
| 根拠 | k=2.5の効率はN=20で0.69、50で0.50、100で0.42。k=5ではN=100で0.83。Sirilはこの方式だけ既定を5.0にしている |
| 影響 | 100枚を重ねても、雑音は単純平均の約42枚分しか減らない |
| 改善案 | この方式専用の係数を持たせ、既定を5.0付近にする |
| 代替案 | 残差のMADから正規分布換算の尺度を作り、kの意味を他方式とそろえる |
| 検証方法 | `verification/linearfit_k.py`。k=5では10枚で外れ値1枚を除けないので、A06の案内と一緒に入れる |
| 優先度 | Medium |
| 確信度 | High |
| 分類 | 統計的に不適切 |

### A12 ノイズ除去の強さが画像の雑音を見ない固定値になっている

| 項目 | 内容 |
| --- | --- |
| 対象 | `BM3DDenoising`([BM3DDenoising.swift:5](../../Astrux/processing/BM3DDenoising.swift#L5))、`nonLocalMeans`、`waveletDenoise`([SharpeningProcessor.swift:500](../../Astrux/processing/SharpeningProcessor.swift#L500)) |
| 問題 | BM3Dはσ=0.03、NLMは0.04、Waveletは0.025/0.012/0.006で固定 |
| 根拠 | 背景0.02、雑音σ=0.002の線形画像で、振幅10σの星のピークはBM3Dで4%、Waveletで7%、NLMで39%しか残らない。振幅0.3の星もBM3Dで67%になる |
| 影響 | Stretch前の画像に使うと微光星がほぼ消える。Stretch後なら雑音も大きいので、影響は小さくなると考えられる(未計測) |
| 改善案 | 背景のMADからσを推定し、閾値をその倍率で決める。星はマスクで保護する |
| 代替案 | 強さのスライダーを付け、Stretch前では使えないようにする |
| 検証方法 | `verification/post.py denoise` |
| 優先度 | Medium |
| 確信度 | High |
| 分類 | 統計的に不適切 |

### A17 画素合成のワーカーが2に制限されている

| 項目 | 内容 |
| --- | --- |
| 対象 | `StackMemoryPlanner.plan`([StackMemoryPlanner.swift:129](../../Astrux/processing/StackMemoryPlanner.swift#L129)) |
| 問題 | 棄却系の既定が `min(2, コア数)` になっている |
| 根拠 | M2 Max、1200×900・20枚の3回中央値で、σクリップは2ワーカー1.35秒、8ワーカー0.66秒。Winsorizedは2.16秒と0.82秒。出力は全条件でビット一致した |
| 影響 | コアに余裕があるMacで合成が約2倍遅い |
| 改善案 | macOSでは高性能コア数を上限にし、メモリ予算の範囲で決める |
| 代替案 | ワーカー数は変えず、棄却処理をベクトル化する |
| 検証方法 | `verification/workers.py`。24〜33MPのRAWでは、デコードと描画が律速になる可能性があるので実写で測り直す |
| 優先度 | Medium |
| 確信度 | Medium |
| 分類 | 性能改善の余地がある |

### A21 フレーム品質のFWHMがSNRに左右される

| 項目 | 内容 |
| --- | --- |
| 対象 | `StackFrameQuality.profile`([StackFrameQuality.swift:69](../../Astrux/processing/StackFrameQuality.swift#L69)) |
| 問題 | 2σを超えた画素の2次モーメントを使う |
| 根拠 | 同じ3.0pxの星で、ピークSNR 12なら3.55px、200なら3.03px。真円度も0.77と0.97に分かれた |
| 影響 | 暗いコマを「星像が悪い」と判定しやすい。SNRとFWHMを別の指標として使えない |
| 改善案 | 既存の `StarPSF.fit` か、重み付きモーメントを使う |
| 代替案 | SNRが一定以上の星だけで測る |
| 検証方法 | `verification/post.py centroid` |
| 優先度 | Low |
| 確信度 | High |
| 分類 | 統計的に不適切 |

## 7. 参考文献

- Rosner, B. (1983). Percentage Points for a Generalized ESD Many-Outlier Procedure. *Technometrics* 25(2), 165–172.
- Hyndman, R. J., Fan, Y. (1996). Sample Quantiles in Statistical Packages. *The American Statistician* 50(4), 361–365.
- Fruchter, A. S., Hook, R. N. (2002). [Drizzle: A Method for the Linear Reconstruction of Undersampled Images](https://arxiv.org/abs/astro-ph/9808087). *PASP* 114, 144–152.
- Siril 1.4.0 ソース: [rejection_float.c](https://gitlab.com/free-astro/siril/-/blob/1.4.0/src/stacking/rejection_float.c)、[median_and_mean.c](https://gitlab.com/free-astro/siril/-/blob/1.4.0/src/stacking/median_and_mean.c)、[normalization.c](https://gitlab.com/free-astro/siril/-/blob/1.4.0/src/stacking/normalization.c)、[settings.c](https://gitlab.com/free-astro/siril/-/blob/1.4.0/src/core/settings.c)
- [Siril: Stacking](https://siril.readthedocs.io/en/stable/preprocessing/stacking.html)
