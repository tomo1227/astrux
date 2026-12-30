# Stackアルゴリズム詳細

スタックでは、コマを位置合わせし、背景の明るさをそろえ、同じ座標の画素を統合する。外れ値を取り除く[Kappa Sigmaなどの方式](./stack-rejection.md)と、出力格子を細かくする[RGB Drizzle](./drizzle.md)は、変更する処理段階が異なる。

## 1. 位置合わせ

[ImageStackProcessor.swift](../../Astrux/ImageStackProcessor.swift) で向き・サイズを基準画像に揃える。
空は長辺1024 px以下の縮小画像上で LoG 近似により星候補を検出し、ブラシで指定した地上領域の候補を除く。
[StarRegistration.swift](../../Astrux/processing/StarRegistration.swift) では候補ごとに近傍の星から三角形を作り、辺の長さの比と頂点の向きが近い組み合わせを探す。検出された星の明るさ順が変わっても、最も明るい星だけに候補探索を依存しない。
三角形から一様な倍率（0.92〜1.08）、回転（±30°）と並進を含む相似変換の候補を作り、周囲の星との一対一対応が多いものを選ぶ。対応が6点以上かつ少ない方の候補数の22%以上、残差の RMSE が検出解像度で1.2 px以下なら粗合わせとして使用する。
各コマは、基準画像との直接照合と、最後に基準画像へ整合できたコマとの照合結果を探索の初期値として試す。基準画像の星を使った精密化を優先し、それに失敗した場合だけ、基準へ整合済みのコマから得た星対応をフォールバックに使う。フォールバックだけで処理したコマは次の照合基準に昇格させず、相対誤差の累積を抑える。直前アンカーの推定が射影変換の場合、隣接コマの変換を基準座標へ戻す際に射影変換を使い、次コマの探索初期値には合成変換の画面中央でのアフィン近似を使う。原寸の重心探索半径は検出解像度の4 px相当を基本に、4〜32 pxの範囲にする。三角形の照合が成立しない場合も、固定カメラでの小さな移動に対応するため、原寸で星を探す。初期値のまま採用せず、原寸で求めた変換に通常と同じ精度・分布の基準を適用する。

中央のコマなどを基準にすると、最初に処理するコマが基準から時間的に最も離れ、たどれるコマもまだない。そこで、全コマを一度処理した後、基準の星に整合できなかったコマを再試行する。整合済みのコマのうち並び順の近い8枚と先頭側の4枚を候補とし、三角形照合の一致数が最も多いコマから変換を予測する。成功したコマも次の候補に加え、新たに成功するコマがなくなるまで繰り返す。採用の基準は1回目と同じである。前後のコマも整合できず、時間が大きく空いた先のコマは、再試行でも除外されることがある。

画面全体を一つの相似変換として粗合わせできない場合や、粗照合の対応点しか使えない場合、交差検証 P90 が0.5原寸 pxを超える場合は、基準画像の星を4領域に分けて個別に照合する。複数領域の対応を原寸で重心測定し、統合した対応に対して RANSAC を行う。少なくとも2領域に各6点以上の支持があり、元画像と基準画像の両方で十分分散し、交差検証 P90 が2原寸 px以下の候補だけを採用する。さらに、変換後の四隅と中央で向き・局所倍率（0.8〜1.25）・回転（±30°）を検査し、射影変換の分母が不安定なものを除く。広角で長く撮影すると、正しい変換でも四隅の倍率がこの範囲を超える。そこで、範囲を外れた変換も、焦点距離を1つ持つカメラの純粋な回転 $KRK^{-1}$ との四隅のずれが長辺の半分の1%以内で、回転が合計30°以内なら採用する（[CameraRotation](../../Astrux/processing/CameraRotation.swift)）。得られた変換から基準画像の他の星も探索し、支持が増えた場合は再フィットする。

通常の精密化における探索半径は、粗合わせで予測した星の位置からの探索範囲であり、`maxCorrection` は粗合わせに対する追加補正を四隅でその2倍以内に制限する。どちらも基準画像からの絶対移動量の上限ではない。ただし、相似変換による粗合わせが画面全体の歪みに追従できない場合、この制約より先に対応点不足で失敗する。領域別照合からの全体フィットでは粗合わせとの差を一律に制限せず、上記の支持・残差・幾何条件で妥当性を判定する。

| 方式 | 精度と失敗時の挙動 | 速度・実装コスト |
| --- | --- | --- |
| 基準画像への直接照合 | 誤差が累積しにくいが、共通の星が不足すると失敗する | 通常は低い。大きな変形時は領域別照合が追加で必要 |
| 隣接フレームの変換を連結 | 近いフレームは照合しやすいが、連結だけでは誤差が累積する | 低い。基準画像の星で再フィットし、失敗時は基準アンカーを更新しない |
| キーフレームと全体最適化 | 複数の観測でドリフトを抑えられるが、誤対応の影響と連結不能な区間への対策が必要 | メモリ・計算・実装コストが高い。現状は未採用 |

現在は直接照合を優先し、必要に応じて領域別照合と隣接フレームの予測を併用する。隣接変換の射影成分は探索に使うが、基準画像の星から再測定して最終変換を求める。共通の星が少なすぎる場合などは誤った変換を強制採用せず、そのコマを除外する。

粗合わせを初期値とし、長辺2048 px以下の基準画像を6×4に分けて候補を分散させる。[StarCentroid.swift](../../Astrux/processing/StarCentroid.swift) は原寸の小さな領域を最大16個ずつ並べ、線形 RGB で一括して読み戻す。各領域で局所背景とノイズを推定し、近くの星像と混ざらない範囲で重心をサブピクセル測定する。重心対応による精密化に失敗した場合は粗照合の対応点も使う。候補の支持数に3点以上の差がある場合は支持の多い変換を優先し、差が小さい場合は交差検証 P90 を比較する。
[StarAlignment.swift](../../Astrux/processing/StarAlignment.swift) は RANSAC で誤対応を落とし、相似・アフィン・射影変換を比較する。一部の領域に偏った候補は候補選びの段階で除外し、画面全体で一致する別の候補を探す。対応星の半数以上に支持され、画面内に十分分散し、変換補正量が粗合わせから探索範囲の2倍以内に収まる候補を採用する。3分割交差検証の P90 は位置合わせ品質として保持し、1 pxを超えただけでは変換を破棄しない。ただし、対応星とみなす距離と同じ2原寸 pxを超える候補は、偶然の一致とみなして採用しない。対応星が24個未満のときは偶然に一致しやすいため、上限を1原寸 pxにする。自動フレーム選別で「位置合わせ精度（P90）」を選ぶと、誤差の小さい写真を上位にする。自動フレーム選別が未設定なら、手動除外した写真を除き、位置合わせに成功した写真をすべて合成する。位置合わせできない写真は選別設定にかかわらず合成対象から外れる。より複雑なモデルへの切替は、対応星の支持数または検証残差が改善する場合に限る。プレビューには最終フィットの RMS と、採用した対応星の交差検証 P90 を別々に表示する。

空間分布は基準画像と対象画像の両方で確認し、集中またはほぼ直線状の対応点を除外する。射影変換では、RANSAC の5点から1点を除いた組も両画像で直線状になっていないか確認し、フィット時には連立方程式の退化も検査する。

RANSAC の試行回数は、最良候補の最終フィットに残ったインライア率から成功確率99%を目安に更新し、16〜256回に制限する。候補が得られない場合は最大256回試行する。

最小二乗フィットは「Least Squares Solver」で QR Decomposition、SVD、Normal Equations から選べる。既定は QR Decomposition。選択はプロジェクトごとに保存される。
最終変換で空をワープし、基準を含めて2枚未満なら未整列画像を混ぜず失敗を通知する。既定の補間はBicubicで、ビルド時にコンパイルした[Metalカーネル](../../Astrux/processing/StackResamplingKernel.metal)をCore Imageから呼び出す。Lanczos、RGB Drizzle、周辺歪み補正も同じカーネルで処理する。歪みは、基準と各コマが同じレンズで写るとみなし、$x_d = x_u(1+k r^2)$ の係数 $k$ を系列全体で1つ推定する（[LensDistortion](../../Astrux/processing/LensDistortion.swift)）。歪みを除いた座標で射影変換を当て直し、推定に使わない半分の対応星で残差の2乗和が10%以上減ったときだけ適用する。BicubicとLanczosは負の重みを持つため、そのままでは明るい星の周囲に暗い輪ができる。補間に使う画素の最大値と中央4画素の最大値との差が、中央4画素の明暗差の4倍を超えると輪とみなし始め、8倍以上では出力を中央4画素の最小値より暗くしない。雑音だけの場所では条件を満たさないので、背景は明るく偏らない。輪の負の光を消す分、FWHMが1.8画素の細い星では光量が0.3〜0.7%増えるが、2.5画素では0.2%以下である。歪み補正のないBilinearだけはCore Imageの変形を使い、読み込んだ画像を線形の中間画像に変換してから行う。空マスクの変形には、行き過ぎた値が出ないBilinearを使う。基準のコマは動かさないため補間しない。
固定カメラを前提とし、地上マスクがある場合、地上は星の変換を適用していない入力から別に統合する。
「標準」では空マスクも各コマと同じ変換で移し、空として十分に指定された領域だけを空の統合に使う。マスクの境界では被覆率に応じて空の寄与を徐々に切り替え、残りを地上の統合結果と混ぜることで、サンプルの切替による線を抑える。

## 2. 背景の正規化

[StackBackgroundNormalizer.swift](../../Astrux/processing/StackBackgroundNormalizer.swift) で空と地上をそれぞれ処理する。
リニア RGB に変換し、共通して写っているマスク内のサンプルについて、基準と対象の差の中央値をチャンネルごとに求め、そのチャンネルに加算する。光害や薄明で背景の色が変わっても、色ごとに基準へそろう。星や一時的な明点が少数なら、背景の推定に影響しにくい。
比較できる画素が少なすぎる場合はそのフレームを補正しない。

共通領域で採ったサンプルの集合を $P$ とすると、チャンネル $c$ の補正は $C'_{j,c}=s_jC_{j,c}+\Delta_{j,c}$、$\Delta_{j,c}=\operatorname{median}_{p\in P}(C_{\mathrm{ref},c}(p)-s_jC_{j,c}(p))$ になる。倍率 $s_j$ は薄雲などによる透過率の変化を表し、位置合わせで対応が付いた星の光量比（基準/対象）の中央値から求める（[StarPhotometry](../../Astrux/processing/StarPhotometry.swift)）。使える星が12個未満のとき、差が1%以下か中央値の標準誤差の3倍以下のとき、0.25〜4倍の範囲を外れるときは $s_j=1$ とする。地上の統合では常に $s_j=1$ である。

加重平均方式の雑音重みは [StackNoiseWeights](../../Astrux/processing/StackNoiseWeights.swift) で求める。独立な雑音を持つコマの平均では、分散の逆数に比例する重みで結果の雑音が最小になる。コマの雑音を $\hat\sigma_j$ とすると、明るさをそろえた後の雑音は $s_j\hat\sigma_j$ なので、$w_j\propto1/(s_j\hat\sigma_j)^2$ とする。$\hat\sigma_j$ は、画像に散らした最大25か所の64×64画素の区画で、水平に4画素離れた輝度の差の絶対値の中央値から求める（$1.4826/\sqrt2$ 倍）。差を取ると背景の傾きが消え、中央値を使うと星の影響を受けにくい。補間は移動量によって雑音を違う度合いで平滑化するため、測定には変形前の画像を使う。測れないコマは雑音が中央値のコマと同じ重みにし、量子化で雑音が0に見えるコマの重みが突出しないよう、$\hat\sigma_j$ には中央値の1/4の下限を設ける。

### 星像に基づく品質

[StackFrameQuality](../../Astrux/processing/StackFrameQuality.swift) は、フレームの選別と品質重みに使う指標を、対応の付いた星から最大64個測り、中央値を取る。飽和した星と、ピークが背景雑音の8倍以下の星は使わない。

FWHM・真円度・PSF Signalは、星の共分散行列 $C$ から求める。測定では $W=C+I$ のガウス窓を星に掛け、窓付きの共分散 $S$ を測って $C=(S^{-1}-W^{-1})^{-1}$ に更新することを、値が落ち着くまで繰り返す。窓が遠くの雑音を抑えるので、暗い星の裾を切り捨てなくても値が安定する。窓を星より $1$ px² 広く取るのは、1行だけ明るい画素に窓が吸い寄せられてつぶれるのを防ぐためである。光量は窓付きの総和に $\sqrt{\det C/\det S}$ を掛けて求める。FWHMは $C$ の固有値の平均から $2.355\sqrt{(\lambda_1+\lambda_2)/2}$、真円度は $\sqrt{\lambda_2/\lambda_1}$、PSF Signalは光量を $\mathrm{FWHM}^2$ と雑音で割った値である。

## 3. 画素単位の統合

[StackPixelCombiner.swift](../../Astrux/processing/StackPixelCombiner.swift) は、各座標の RGB をチャンネルごとに統合する。
ワープで生じた透明な領域はサンプルとして数えず、実際に写った黒画素は数える。入力は帯状に読み、リニア RGB の浮動小数点で処理する。空・地上の統合とブレンドも帯ごとに完了させ、原寸の sRGB 出力バッファへ書き込む。マスクが完全に空または地上を選ぶ帯は、不要な側の統合を省く。

Mean・Weighted Mean・Drizzle・Sum・Min・Max は、帯について1フレームずつ描画し、画素ごとの累積値だけを保持する。フレーム順を変えずに加算する。Median・Percentile は帯内の全フレームの画素値を保持し、16枚以下は挿入ソート、17枚以上は選択アルゴリズムで必要な順位だけを求める。Percentile Clip Meanも中央値を選択した後、範囲内の値だけを走査して平均する。ほかのクリッピング方式は、帯内の全フレームの画素値をソートしてから計算する。
[StackMemoryPlanner.swift](../../Astrux/processing/StackMemoryPlanner.swift) はアルゴリズム別に入力、出力、サンプル・スクラッチのサイズを見積もり、帯高とワーカー数を決める。Streamingでは入力と出力のRGBA float32各1面（32 bytes/pixel）と、標準の空マスクを使う場合の被覆率（4 bytes/pixel）を計上する。サンプル方式では入力RGBA float32をフレーム分と出力RGBA float32を画素ごとに計上する。`SIMD3<Float>`サンプルとチャンネル・スクラッチはワーカーごとに1組だけ必要だが、計画上は安全側に各行に1組ずつ計上する。

Macではメニューバーの「スタック」→「メモリ設定」から、作業予算を利用可能メモリの割合（1〜100%、初期値50%）または固定容量（0.1〜1024 GiB）で指定できる。利用可能量はMacのメモリ統計から推定し、どちらの方式でも1 GiBと利用可能量の10%の大きい方を残す。設定はアプリ全体に保存され、各帯の統合開始時に反映される。メモリ統計の取得に失敗した場合はログに記録し、Streaming 32 MiB、サンプル保持方式64 MiBを使う。iPhone・iPadでは従来どおり、それぞれ最大32 MiB・64 MiBとし、実機では統合中の出力サイズを差し引いた利用可能メモリの8分の1以下にさらに制限する。最低1行分も確保できないときはスタックを失敗させる。最終出力画像、入力画像、Core Image内部バッファは別に必要なため、これはプロセス全体の上限ではない。

Macの外側の出力帯は画像幅・フレーム数・方式と作業予算に応じて高さを決め、空と地上の両方を処理するときは必要量が大きい方に合わせる。出力帯のRGBA8換算サイズは別途32 MiB以下に制限する。作業予算が大きくても、サンプル保持方式の帯は可能な範囲でワーカー間に分割する。進捗は出力帯ごとに更新するため、帯が大きいほど更新間隔は広くなる。iPhone・iPadは従来どおり出力帯の高さを画像の約100分の1以下に制限する。

MacのMeanは29枚以下の場合、作業領域を増やしすぎないよう設定された予算と128 MiBの小さい方を使い、30枚以上の場合は設定された予算を使う。Weighted Mean・Sum・Min・Maxは枚数にかかわらず設定された予算と128 MiBの小さい方を使う。入力画像やCore Imageなどは別途メモリを使う。Drizzleとサンプル保持方式にはこの制限を適用しない。
[StackProcessingScheduler.swift](../../Astrux/processing/StackProcessingScheduler.swift) はメモリ計画に収まるワーカー数とタイルを実行する。既定のワーカー数は、Streamingが1、サンプル保持方式はiPhone・iPadで最大2、Macでは高性能コア数までとする。Macで2を超えるのは、作業予算の中で1ワーカーが64行以上を受け持てる場合に限る。タイルごとに全フレームを描画するため、細いタイルに分けると描画回数の増加が並列化の効果を上回る。タイルごとの結果は別々の出力行に書き、各タイルでは元のフレーム順で同じ演算を行うので、ワーカー数を変えても画素の加算順は変わらない。処理の各タイル・フレームでキャンセルを確認し、ワーカー完了前に出力バッファを解放しない。
実測ではMeanの帯処理に複数ワーカーを使っても改善を確認できなかったため、ストリーミング方式は1ワーカーにする。Median・Percentile・Sigma Clippingなど、サンプルを保持するタイル方式は、CPU数・作業予算・タイル数に応じて最大2ワーカーまで実行する。最終的な空・地上のブレンドは従来どおり外側の帯単位で順に行う。
最終画像のデータプロバイダは、帯の描画先に使ったバッファをコピーせずに保持する。色の深さは16ビット／チャンネルのsRGBで、iPhone・iPadで空きメモリが足りないときだけ8ビットにする（[OutputDepth](../../Astrux/processing/OutputDepth.swift)）。Stretchの入力になるリニア画像はRGBA float32で別に保持し、メモリが足りないときだけhalf-floatにする（[LinearStackImage](../../Astrux/processing/LinearStackImage.swift)）。補正・ノイズ除去・鮮鋭化・Stretchの結果と、TIFF・PSDの書き出しも同じ深さを使う。

画像入力は読み込み時にデコードされた `StackImage` の `CGImage`（iOSでは `UIImage`）を参照し、Core Imageの変換・ワープ・背景補正は遅延評価する。統合用に全フレームをRGBA float32の全面画像へ複製せず、必要なタイルだけを描画する。カメラRAWは、画面表示には現像済みの画像を使い、位置合わせとスタックには、トーンカーブ・ノイズ除去・シャープネスを切った `CIRAWFilter` の線形出力を使う（[linearRaw](../../Astrux/StackImage.swift)）。基準露出の補正は倍率なので残す。このため、スタック直後の画像は現像済みのプレビューより暗く見える。明るさはStretchで調整する。iOSの表示用RAW画像は取り込み時に画像全体をレンダリングするため、入力画像自体の保持量やCore Image内部のデコード・キャッシュ量はこの作業予算では制御できない。タイルのディスク退避は行わず、画像の読み込み・保存以外に明示的なディスクI/Oはない。

画素の有効なサンプルを $C_j$ とすると、平均系の出力は $\sum_j w_j C_j/\sum_j w_j$ になる。通常のMeanは $w_j=1$、空のWeighted Meanでは雑音重みと品質重み（設定時）の積を使う。PSF Signalは信号対雑音比の2乗で、雑音の分散を既に含むため、選んだ場合は雑音重みを掛けない。「Mean」のまま品質重みを有効にした場合は品質重みだけを使う。標準の空マスク境界とDrizzleでは上記と別に被覆率が重みに入る。Drizzleの被覆率については[RGB Drizzle](./drizzle.md)を参照。

Median・Percentile では必要な順位の値を選択し、隣り合う順位の間を線形補間する。$p=0.5$ が中央値にあたる。入力が $[0.1,0.3,0.5,0.9]$ なら、位置 $1.5$ を挟む $0.3$ と $0.5$ の中間、$0.4$ を返す。

```swift
let index = Float(sorted.count - 1) * percentile
let low = Int(index)
let high = min(low + 1, sorted.count - 1)
return sorted[low] + (sorted[high] - sorted[low]) * (index - Float(low))
```

この抜粋は先頭インデックスが0のソート済み配列（またはその先頭スライス）を前提とする。空のサンプル集合は呼び出し側で除き、$p$ は $[0,1]$ の範囲に制限する。

| 方式 | 統合方法 |
| --- | --- |
| `mean` | 有効なサンプルの算術平均 |
| `median` | 中央値。偶数なら中央2点の平均 |
| `max` | 最大値 |
| `min` | 透明な欠損を除いた最小値 |
| `sum` | 有効な値の加算。最大値による正規化はせず、出力範囲を超える明部はクリップされる |
| `percentile` | 選択したサンプルの位置 $(N-1)p$ を線形補間 |
| `sigmaClipMean` | 中央値から $k\sigma$ を超える値を除外し、残った値で最大5回反復して平均。$\sigma$ は標本標準偏差（分母 $N-1$）。3点未満では除外しない |
| `kappaSigmaClipping` | 平均から $k\sigma$ を超える値を除外し、残った値で最大5回反復して平均。$\sigma$ は標本標準偏差（分母 $N-1$）。3点未満では除外しない |
| `percentileClipMean` | 中央値 $M$ を基準に $M\pm w\lvert M\rvert$（$w$ は既定0.2、5〜50%で変更可）に入る値を1回の判定で残して平均。範囲内の値がなければ中央値。順位によるトリム平均ではない |
| `madClipMean` | 中央値を中心に、正規分布に換算した MAD（絶対偏差の中央値 × 1.4826）の $k$ 倍を超える値を除いて平均 |
| `medianSigmaClipMean` | 中央値から標本標準偏差の $k$ 倍を超える値を中央値で置き換えてから平均 |
| `winsorizedSigmaClipMean` | 極端値を丸めて標本標準偏差を繰り返し推定し、その $k$ 倍を超えて中央値から離れた元の値を除外して平均 |
| `linearFitClipMean` | 画素値を昇順に並べて順位に対する最小二乗直線を求め、平均絶対残差の専用係数（既定5.0）倍を超える値を除いて平均 |
| `generalizedESDMean` | Rosnerの両側Generalized ESD検定（有意水準0.05、候補は有効値の最大20%）で外れ値を除いて平均 |
| `weightedMean` | 雑音の分散の逆数に比例する重みを付け、有効画素の重み合計で割る |
| `drizzleIntegration` | 星stackのみ。位置合わせしたRGB画素を細かい格子に投影し、各出力画素との重なり面積とフレームの品質重み（設定時）で加重平均する |
| `minHorizonNoise` / `maxHorizonAccuracy` | 星stackのみ。`sigmaClipMean` と同じ外れ値除外の後、残った標本の順位分布の25〜75%（中央の50%）を平均する。両端で順位区間の一部だけが入る標本は、その割合を重みにする |

Min Horizon Noiseは地平線マスクを広めにぼかして境界をなじませる。Max Horizon Accuracyは位置合わせ前に各フレームの空を切り出し、地上の写り込みを抑え、追加のぼかしなしで合成する。どちらも星stackで選ぶと「星像保護」の地平線設定より優先される。地上固定を使わない場合や地上マスクがない場合、出力は同じになる。Starry Landscape Stackerの公開説明に沿った独自実装で、外れ値判定やマスク処理が同一とは限らない。

Drizzle Integrationの倍率選択、ドロップの面積、コマ間の加重平均は[RGB Drizzleの詳細](./drizzle.md)を参照。

最後に選択した [BlendPolicy](./blending.md) と地平線設定に従って空と地上を合成する。
選択した方式の結果に外れ値を戻さないよう、追加の平均混合・全体ゲイン調整・自動平滑化は行わない。

追加の外れ値除外方式はSirilを参考にしたAstrux独自の実装である。反復としきい値の違いは[外れ値除外の詳細](./stack-rejection.md)を参照。

## 4. 工程別テスト

[StackingTests.swift](../../AstruxTests/StackingTests.swift) の各スイートを Xcode の Test Navigator から個別に実行できる。

| スイート | 検証内容 |
| --- | --- |
| `StackRegistrationTests` | 原寸での重心測定、変換モデルの選択とワープ、外れ値や局所に偏った対応の除外、地上の固定、同梱の実写5枚 |
| `StackBackgroundNormalizerTests` | マスクと共通領域だけで背景を補正し、星のコントラストを保持 |
| `StackPixelCombinerTests` | 画素単位の統合、反復クリッピング、欠損と黒の区別 |
| `StackRejectionTests` | 外れ値を除ける枚数、背景の偏り、枚数不足の警告 |
| `StackPipelineTests` | 色ドリフトと薄雲を含む合成写真を全工程に通し、背景の色と星の光量を確認 |

コマンドから1スイートだけ実行する例:

```sh
xcodebuild -project Astrux.xcodeproj -scheme Astrux \
  -destination 'platform=macOS,arch=arm64' CODE_SIGN_IDENTITY=- \
  test -only-testing:AstruxTests/StackPixelCombinerTests
```

### 合成画像による比較

`benchmarks/StackingBenchmark.swift` は512×257 px、24フレームの合成入力を使い、統合と結果の描画を計時する。比較元と変更後をそれぞれ `-O -whole-module-optimization` でコンパイルし、各方式を別プロセスで3回実行した。比較元は `e183636`、計測環境は Apple M2 Max、macOS 27.2.1、Swift 6.4.2。処理時間は3回の中央値、ピークRSSは `/usr/bin/time -l` で計ったプロセス全体の値。

| 方式・変更後の標準ワーカー数 | 統合・描画 前 → 後 | 最大RSS 前 → 後 |
| --- | ---: | ---: |
| Mean（1） | 0.096 → 0.058 秒 | 98.1 → 85.5 MiB |
| Median（2） | 0.179 → 0.145 秒 | 98.1 → 107.8 MiB |
| Sigma Clipping（2） | 0.212 → 0.165 秒 | 98.0 → 107.8 MiB |

変更後のCPU時間中央値はMean（1ワーカー）0.054秒、Median（2ワーカー）0.207秒、Sigma（2ワーカー）0.243秒。処理の壁時計時間に対するCPU時間の比（1論理コアを100%とする）はMeanが約87%→92%、Medianが約94%→143%、Sigmaが約95%→147%だった。サンプル保持方式は実時間が短縮した一方、CPU並列度と最大RSSが増加した。作業予算は明示的に上限を設け、実機では利用可能メモリの8分の1以下に制限する。ブロック入出力回数は全実行で0だったが、合成入力のため実ファイル読み込み時のI/Oは評価できない。短時間の合成データによる比較であり、実写RAWを含む全工程の性能を示すものではない。

帯予算を16・32・64 MiBにして計測したところ、Meanの実時間はすべて約0.055秒でほぼ変わらなかった。Medianは約0.273・0.184・0.146秒、Sigmaは約0.297・0.208・0.165秒で、サンプル保持方式では帯を大きくすると描画回数が減り高速化する一方、作業メモリが増える。この結果を受け、当時の標準予算をStreaming 32 MiB、サンプル保持方式64 MiBとした。

変更後の再計測例（`/tmp/stack-benchmark` は生成する実行ファイル）:

```sh
swiftc -O -whole-module-optimization -D STACK_BUDGET \
  benchmarks/StackingBenchmark.swift Astrux/processing/StackRejection.swift \
  Astrux/processing/StackRejectionParameters.swift Astrux/processing/OutputDepth.swift \
  Astrux/processing/LinearStackImage.swift \
  Astrux/processing/ImageProcessingMemory.swift Astrux/processing/StackMemoryPlanner.swift \
  Astrux/processing/StackProcessingScheduler.swift Astrux/processing/StackPixelCombiner.swift \
  -o /tmp/stack-benchmark
/usr/bin/time -l /tmp/stack-benchmark median
```

`mean` を `median` または `sigma` に変更できる。帯予算とワーカー数は第2・第3引数で設定する。変更前を比較する場合は、そのリビジョンの `StackPixelCombiner.swift` を使い、`-D STACK_BUDGET` と追加引数を省く。

### 実写画像で枚数・アルゴリズム別に計測する

`benchmarks/benchmark-raw-stack.sh` は、画像フォルダーからファイル名順に指定枚数を読み、スタックアルゴリズムを実行する。既定では `~/Desktop/astral` の5・10・20枚を Mean・Median・Sigma Clippingで各1回計測する。

`make benchmark 5` や `make benchmark 10` は全対応アルゴリズムを指定枚数で1回ずつ計測し、成功すると `benchmarks/benchmark-5.csv` や `benchmarks/benchmark-10.csv` を上書きする。枚数を省略した `make benchmark` は5枚で実行する。

```sh
benchmarks/benchmark-raw-stack.sh \
  --directory "$HOME/Desktop/astral" \
  --algorithms mean,median,sigma \
  --counts 5,10,20 \
  --runs 3
```

計測結果を1回につき1行の表で表示する。`Stack (s)` は画素統合と出力画像の描画にかかった秒数、`CPU (s)` は同処理のCPU時間、`Peak (MiB)` はプロセス全体の最大常駐メモリである。`Prepare (s)` は画像ファイルの読み込み準備時間を示す。RAWの遅延デコードが発生する場合、その時間はスタック処理に含まれる。Percentileは75パーセンタイル、Sigma Clippingはσ=2.5で計算する。

この計測では位置合わせと背景補正を行わず、RAWの向きを適用して画素統合だけを行う。同じ大きさの画像が必要で、先頭から指定枚数を使う。`weightedMean` は全フレームの重みを1とするためMeanと同じ条件になる。Drizzleは位置合わせ後の被覆情報を必要とするため対象外。メモリ予算とワーカー数は `--budget-mib` と `--workers` で指定でき、`0` はPlannerの既定値を使う。

7008×4672の実写5枚をApple M2 Maxで統合した比較では、サンプル用スクラッチの過大見積もりを修正し、帯を大きくした結果、3回の実時間中央値はMedianが10.70秒から6.59秒、Percentileが10.85秒から6.86秒になった。別の各1回のMedian計測では最大RSSが約955 MiBから966 MiB、ピーク物理フットプリントが約477 MiBから564 MiBに増えた。位置合わせや最終的な空・地上のブレンドを含まないため、アプリ全工程の時間ではない。

実写5枚（7008 × 4672）を原寸で、前景の中央値スタックとフェザーブレンド込みで検証する場合は、Apple Silicon Mac で次を実行する。フィットに使っていない星をワープ後の画像から再測定し、各フレームの P90 が1 px以下であることと、合成後の星像の広がりを確認する:

```sh
xcodebuild -project Astrux.xcodeproj -scheme Astrux \
  -destination 'platform=macOS,arch=arm64' -configuration Release \
  ARCHS=arm64 ENABLE_TESTABILITY=YES CODE_SIGN_IDENTITY=- \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=STACK_PERFORMANCE_TEST \
  test '-only-testing:AstruxTests/StackRegistrationTests/stacksFullSizeSampleWithForegroundProtection()'
```

## 参考

- [Siril: Registration](https://siril.readthedocs.io/en/stable/preprocessing/registration.html): 星の三角形照合と幾何変換。
- [Siril: Dynamic PSF](https://siril.readthedocs.io/en/stable/Dynamic-PSF.html): 局所背景と星像を用いた中心位置測定の考え方。
- [Astropy: mad_std](https://docs.astropy.org/en/stable/api/astropy.stats.mad_std.html): MAD から頑健な残差スケールを推定。
- [Siril: Stacking](https://siril.readthedocs.io/en/stable/preprocessing/stacking.html): 加算型の背景補正、欠損を除いた画素ごとの統合。
- [Sirilの外れ値除外実装](https://github.com/gnthibault/siril/blob/master/src/stacking/rejection_float.c): 追加方式の判定方法の参照。
- [NIST: Generalized ESD Test](https://www.itl.nist.gov/div898/handbook/eda/section3/eda35h3.htm): 検定式と検証に用いた臨界値。
- [Astropy: SigmaClip](https://docs.astropy.org/en/stable/api/astropy.stats.SigmaClip.html): 中央値を中心とした反復クリッピングと無効値の除外。
