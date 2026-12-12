# Astruxと他の天体・星景写真ソフトの星像シャープネス処理

[スタック・合成方式の比較](./stack-policy-comparison.md)とは別に、星像の広がりを抑える処理と、統合画像を鮮鋭化する処理を比較します。1行につき1つの処理を並べます。**×** は直接対応する設定がないこと、**—** は参照資料から対応を確認できなかったことを示します。同じ行でも、指標の計算式や処理範囲が同じとは限りません。

## スタック前・統合時の星像保護

FWHM（半値全幅）は星像のピークの半分の高さで測った幅です。同じ画素スケールで比較すると、小さいほど星像が細く写っています。HFD（半光量径）は星の総光量の半分を囲む直径で、FWHMとは異なる指標です。

| 工程・処理 | Astrux | Siril | PixInsight | Sequator | DeepSkyStacker | ASTAP | Astro-Stack | Astro Stacker | Astra | Astraios | Seti Astro Suite Pro | Starry Landscape Stacker | 説明 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| フレーム選別：星像サイズ・形状 | FWHM / Weighted FWHM / 丸さ / 離心率 / HFD | FWHM / weighted FWHM / roundness | `SubframeSelector`：FWHM / Eccentricity | — | — | HFD順に並べて除外 | FWHMで自動除外 | — | — | — | — | — | 星像が太い、または伸びているコマを統合前に除く。 |
| フレーム選別：複合品質スコア | Quality / Rank / 係数指定 / 上位％ / プレビューによる手動除外 | — | `SubframeSelector`：評価式を設定 | — | Scoreの上位指定％ | Quality順に並べて除外 | Rank（SNR・FWHM・星数） | 品質レビューで手動除外 | 自動スコア・フレーム選別 | — | — | — | 星像以外の指標も含めて候補を順位付けする。ASTAPのQualityは星数とHFDに基づく。 |
| 統合：星像の品質で重み付け | Weighted FWHM / PSF Signalの近似 | `Weighted FWHM` | `PSF Signal Weight` | — | — | — | — | — | — | — | — | — | 良いコマの寄与を増やした加重平均。Sirilは星幅と検出星数、PixInsightは星の光の集中度などを使う。 |
| 位置合わせ：画素の補間方式 | 標準（Core Image） / Bicubic / Lanczos-3 / Lanczos-4＋クランプ | Lanczos-4＋クランプ（既定）、Bicubicなど | `StarAlignment`：AutoはLanczos-3 | — | — | — | — | — | — | — | — | — | サブピクセル変換後の画素値を求める。Lanczos系のクランプは明るい星の周囲のリングを抑える。 |
| 位置合わせ：非線形歪み補正 | 対応星から推定する放射歪み補正（SIP非対応） | SIPによるUndistortion | — | `Reduce distortion effects` | — | — | — | — | — | — | — | — | 広角の画面周辺などで星の位置ずれを抑える。星そのものにシャープ処理をかける機能ではない。 |
| 再構成：Drizzle | RGB 2× / 3×（CFA/Bayer非対応） | Drizzle / CFA Drizzle | `DrizzleIntegration` | — | Drizzle / Bayer Drizzle | — | — | — | CFA Drizzle | Drizzle 2× / 3× | — | — | コマごとのずれを使って出力格子を再構成する。画素に対して星像が小さく、サブピクセルのずれと十分なコマがあるときに細部を改善できる。単なる拡大とは異なる。 |
| 統合・合成：地平線付近の星像保護 | 地上固定 / 地平線のノイズ優先・境界精度優先（独自方式） | — | — | `Freeze ground`（空・地上の分離） | — | — | — | — | — | — | — | `Min Horizon Noise` / `Max Horizon Accuracy` | 空と地上の分離と、地平線付近でノイズと星の重複・欠落のどちらを抑えるかの切替は別の機能。 |

DeepSkyStackerのAlignmentにある `Bilinear` / `Bisquared` / `Bicubic` は、公式ガイドでは位置合わせの変換モデルとして説明されているため、補間方式の行には含めていません。

### Astruxの星像保護設定

「マスク」の次にある「星像保護」ステップで、選別、重み付け、補間・再構成、地上固定を設定してから「スタック」に進みます。星像による重み付けは、「スタック」で平均系の方式を選んだ場合に適用されます。自動選別は選んだ指標を正規化して合計し、位置合わせできた候補から上位の指定割合（最低2枚）を採用します。FWHMは星像の広がりから求めたガウス換算値です。丸さと離心率は同じ軸比に基づくので、どちらか一方を使います。カスタム評価はSNR・FWHM・測定できた星数の係数を指定する方式で、任意の式を入力する機能ではありません。

手動除外では、3列に並ぶ写真を押すと右上にチェックが付き、空のスタックから除外されます。もう一度押すと除外が解除されます。「拡大して確認」では、最後に押した写真を開きます。手動・自動選別は空にだけ適用します。地上固定を有効にして地上マスクを指定すると、地上は元の全コマを位置合わせせずに統合します。「Min Horizon Noise」は境界を広くなじませ、「Max Horizon Accuracy」はワープ前に空を切り出して硬い境界で合成します。どちらも他製品と同じ処理ではありません。

RGB Drizzleは「星像保護」の補間・再構成設定で指定できます。星stackポリシーでDrizzle Integrationを選ぶと、標準の補間設定でも2×のDrizzleと面積加重平均が有効になります。RGB Drizzle 3×を指定した場合は3×になります。位置合わせしたRGB画素の中心に正方形のドロップを置く近似で、平均系では出力画素への被覆率を重みに使います。被覆されなかった箇所は最初の採用コマで補います。出力は1億6000万画素までです。デモザイク前のセンサー配列やBayer位相は保持していないため、CFA/Bayer Drizzleには対応しません。周辺歪み補正は対応星の位置残差から推定する別方式で、SIP係数は読み込みません。

## スタック後の星像補正・鮮鋭化

デコンボリューションは、点光源がどのように広がって写るかを表す点像分布関数（PSF）などを使い、ぼける前の像を推定する処理です。アンシャープマスクやウェーブレットの強調は、指定した大きさの細部のコントラストを変える処理であり、同じ種類のぼけを復元する機能ではありません。

| 処理 | Astrux | Siril | PixInsight | Sequator | DeepSkyStacker | ASTAP | Astro-Stack | Astro Stacker | Astra | Astraios | Seti Astro Suite Pro | Starry Landscape Stacker | 説明 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 古典的デコンボリューション | Richardson–Lucy / Split Bregman / Wiener / 空間変動PSF | Richardson–Lucy / Split Bregman / Wiener | `Deconvolution`：正則化Richardson–Lucyなど | — | — | — | — | — | — | Richardson–Lucy、空間変動PSF | — | — | ぼけを推定して補正する。強くかけると星の周囲にリングが出たり、ノイズが目立ったりする。 |
| アンシャープマスク | アンシャープマスク | `unsharp` | `UnsharpMask` | — | — | — | — | — | — | — | — | — | 元画像とぼかした画像の差を加え、局所コントラストを高める。 |
| ウェーブレット・線形多重解像度による強調 | À Trous Wavelets Transform / Multiscale Linear Transform | À Trous Wavelets Transform | `MultiscaleLinearTransform` | — | — | — | — | — | — | Wavelets | — | — | 細部を大きさ別の層に分け、指定した層のコントラストを変える。 |
| マルチスケール中央値変換による強調 | Multiscale Median Transform | — | `MultiscaleMedianTransform` | — | — | — | — | — | — | — | — | — | 中央値フィルターで作った層を強調する。ウェーブレットの線形処理とは異なる。 |
| 学習済みモデルによる補正・鮮鋭化 | BlurXTerminator / Cosmic Clarity Sharpen（TIFFで手動連携） | BlurXTerminator（外部CLI連携） | BlurXTerminator（外部モジュール） | — | — | — | — | `AI Star Deconvolution` | — | — | `Cosmic Clarity Sharpen`、BlurXTerminator連携 | — | 製品ごとに対象や出力が異なる。BlurXTerminatorは星とそれ以外の補正量を分けられ、Astro StackerはプレビューとPNG/TIFFに適用し、線形FITには適用しない。 |

### Astruxの鮮鋭化ステップ

「鮮鋭化」で方式を追加し、上から適用する順に並べます。ノイズ除去結果があればそれを、次に補正済み画像、どちらもなければ元のスタックを入力にし、空と地上を合成した画像全体に適用します。元のスタックと鮮鋭化が完了した画像は別々に保存され、プロジェクトを開き直しても比較・書き出しができます。式と実装は[鮮鋭化](./sharpening-algorithm.md)と[共通の逆畳み込み](./deconvolution-algorithm.md)を参照してください。

内蔵方式は固定のパラメータでリニア輝度を処理します。空間変動PSFは中心側と周辺側で異なるガウスPSFを使う近似で、画像からPSFを測定する方式ではありません。多重解像度の各方式も比較先のソフトの設定や実装を再現するものではありません。タイルの周囲を余分に処理して境界の影響を減らします。

外部方式まで進むと、Astruxは処理を一時停止します。16ビットのリニアTIFFを書き出し、別途用意したBlurXTerminatorまたはSeti Astro Suite Proで、ストレッチやリサイズをせずに処理します。同じ縦横サイズのTIFFを読み込むと残りの方式を続けます。実行ファイルやモデルは同梱していません。TIFFのビット深度を増やしても、スタック出力の時点で失われた階調は戻りません。

## Astruxで切り分ける箇所

フレーム選別と補間は、採用した画素の統合方式とは別に選べます。星像で選別する場合も、地上の統合と空・地上のブレンドは変更せず、空だけに適用できます。一方、重み付けは加重平均の計算に入り、通常の中央値にそのまま適用する設定ではありません。

劣化の箇所を調べるには、中央と四隅の同じ未飽和の星を、元コマ・位置合わせ後のコマ・統合画像で同じ画素スケールに揃えて測ります。元コマ間で星幅に差があるならフレーム選別、位置合わせ直後から太るなら補間、各コマの星像は細いのに統合後に太るなら星の中心の残差を先に調べます。使うコマを減らすと背景ノイズが増え得るため、FWHMと背景ノイズを併記します。

## 参考

- Astrux：[スタックアルゴリズム](./stack-algorithm.md)、[星検出アルゴリズム](./star-detection-algorithm.md)、[ワープ実装](../Astrux/processing/StarAlignment.swift)
- Siril：[Stacking](https://siril.readthedocs.io/en/stable/preprocessing/stacking.html)、[Registration](https://siril.readthedocs.io/en/stable/preprocessing/registration.html)、[Drizzle](https://siril.readthedocs.io/en/stable/preprocessing/drizzle.html)、[Deconvolution](https://siril.readthedocs.io/en/stable/processing/deconvolution.html)、[Unsharp](https://siril.readthedocs.io/en/stable/Commands.html#unsharp)、[À Trous Wavelets](https://siril.readthedocs.io/en/stable/processing/atrouwavelets.html)
- PixInsight：[Image Weighting](https://pixinsight.com/doc/docs/ImageWeighting/ImageWeighting.html)、[Interpolation Algorithms](https://pixinsight.com/doc/docs/InterpolationAlgorithms/InterpolationAlgorithms.html)、[DrizzleIntegration](https://pixinsight.com/forum/index.php?threads/new-drizzleintegration-tool-released.6911/)
- PixInsightの後処理：[公式のMultiscaleMedianTransform解説](https://pixinsight.com/tutorials/mmt-sharpening/index.html)、[Deconvolutionの使用例](https://jonrista.com/the-astrophotographers-guide/pixinsights/proper-use-of-regularized-richardson-lucy-deconvolution/)、[UnsharpMaskとMultiscaleLinearTransformの使用例](https://chaoticnebula.com/pixinsight-sharpening/)
- Sequator：[Manual](https://sites.google.com/view/sequator/manual)
- DeepSkyStacker：[User Guide](https://raw.githubusercontent.com/deepskystacker/DSS/master/Help/english/userguide.htm)、[Score](https://raw.githubusercontent.com/deepskystacker/DSS/master/Help/english/faq.htm#score)、[Technical Details](https://raw.githubusercontent.com/deepskystacker/DSS/master/Help/english/technical.htm#Drizzle)
- ASTAP：[User Manual](https://www.hnsky.org/astap.htm)
- Astro-Stack（Hastrabull）：[README](https://github.com/Hastrabull/Astro-Stack)
- Astro Stacker（Josefino）：[README](https://github.com/Josefino/Astro-Stacker)
- Astra：[README](https://github.com/borisfrast-oss/astra)
- Astraios：[README](https://github.com/majmichu1/Astraios)
- Seti Astro Suite Pro：[README](https://github.com/setiastro/setiastrosuitepro)、[リリースノート](https://github.com/setiastro/setiastrosuitepro/releases)
- Starry Landscape Stacker：[バージョン1.9の処理手順](https://sites.google.com/site/starrylandscapestacker/processing-images-with-starry-landscape-stacker-version-1-9)
- RC Astro：[BlurXTerminator](https://www.rc-astro.com/software/bxt/)、[ML5と外部CLI連携](https://www.rc-astro.com/blurxterminator-ml5/)
