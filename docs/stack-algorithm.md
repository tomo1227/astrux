# Stackアルゴリズム詳細

## 1. 位置合わせ

[ImageStackProcessor.swift](../StarStacker/ImageStackProcessor.swift) で向き・サイズを基準画像に揃える。
空は長辺1024 px以下の縮小画像上で LoG 近似により星候補を検出し、ブラシで指定した地上領域の候補を除く。
[StarRegistration.swift](../StarStacker/processing/StarRegistration.swift) では候補ごとに近傍の星から三角形を作り、辺の長さの比と頂点の向きが近い組み合わせを探す。検出された星の明るさ順が変わっても、最も明るい星だけに候補探索を依存しない。
三角形から一様な倍率（0.92〜1.08）、回転（±30°）と並進を含む相似変換の候補を作り、周囲の星との一対一対応が多いものを選ぶ。対応が6点以上かつ少ない方の候補数の22%以上、残差の RMSE が検出解像度で1.2 px以下なら粗合わせとして使用する。
三角形の照合が成立しない場合も、固定カメラでの小さな移動に対応するため、基準と同じ座標を初期値として星を原寸で探す。初期値のまま採用するのではなく、原寸で求めた変換に通常と同じ精度・分布の基準を適用する。

粗合わせを初期値とし、長辺2048 px以下の基準画像を6×4に分けて候補を分散させる。[StarCentroid.swift](../StarStacker/processing/StarCentroid.swift) は原寸の小さな領域だけを線形 RGB で読み、局所背景とノイズを推定し、連結した星像の重心をサブピクセルで測る。
[StarAlignment.swift](../StarStacker/processing/StarAlignment.swift) は RANSAC で誤対応を落とし、相似・アフィン・射影変換を比較する。一部の領域に偏った候補は候補選びの段階で除外し、画面全体で一致する別の候補を探す。対応星の半数以上に支持され、画面内に十分分散し、3分割交差検証で残差の P90 が原寸で1 px以下のフレームだけを採用する。より複雑なモデルへの切替は、対応星の支持数または検証残差が改善する場合に限る。プレビューには最終フィットの RMS と、採用した対応星の交差検証 P90 を別々に表示する。
最終変換で空をワープし、基準を含めて2枚未満なら未整列画像を混ぜず失敗を通知する。補間方式やRGB Drizzleを指定した場合は、ビルド時にコンパイルした[Metalカーネル](../StarStacker/processing/StackResamplingKernel.metal)をCore Imageから呼び出す。周辺歪み補正を有効にした場合も同じカーネルを使う。
固定カメラを前提とし、地上マスクがある場合、地上は星の変換を適用していない入力から別に統合する。

## 2. 背景の正規化

[StackBackgroundNormalizer.swift](../StarStacker/processing/StackBackgroundNormalizer.swift) で空と地上をそれぞれ処理する。
リニア RGB に変換し、共通して写っているマスク内のサンプルについて、基準と対象の輝度差の中央値を求める。その差を全 RGB チャンネルに加算する。星や一時的な明点が少数なら、背景の推定に影響しにくい。
比較できる画素が少なすぎる場合はそのフレームを補正しない。

## 3. 画素単位の統合

[StackPixelCombiner.swift](../StarStacker/processing/StackPixelCombiner.swift) は、各座標の RGB をチャンネルごとに統合する。
ワープで生じた透明な領域はサンプルとして数えず、実際に写った黒画素は数える。入力は帯状に読み、リニア RGB の浮動小数点で処理する。空・地上の統合とブレンドも帯ごとに完了させ、原寸の sRGB 出力バッファへ書き込む。マスクが完全に空または地上を選ぶ帯は、不要な側の統合を省く。

| 方式 | 統合方法 |
| --- | --- |
| `mean` | 有効なサンプルの算術平均 |
| `median` | 中央値。偶数なら中央2点の平均 |
| `max` | 最大値 |
| `percentile` | ソート済みサンプルの位置 $(N-1)p$ を線形補間 |
| `sigmaClipMean` | 中央値から $k\sigma$ を超える値を除外し、残った値で最大5回反復して平均。$\sigma$ は母標準偏差。3点未満では除外しない |
| `weightedMean` | 背景の補正量が小さいフレームに高い重みを付け、有効画素の重み合計で割る |

最後に選択した [BlendPolicy](./blending-algorithm.md) で空と地上を合成する。
選択した方式の結果に外れ値を戻さないよう、追加の平均混合・全体ゲイン調整・自動平滑化は行わない。

## 4. 工程別テスト

[StackingTests.swift](../StarStackerTests/StackingTests.swift) の各スイートを Xcode の Test Navigator から個別に実行できる。

| スイート | 検証内容 |
| --- | --- |
| `StackRegistrationTests` | 原寸での重心測定、変換モデルの選択とワープ、外れ値や局所に偏った対応の除外、地上の固定、同梱の実写5枚 |
| `StackBackgroundNormalizerTests` | マスクと共通領域だけで背景を補正し、星のコントラストを保持 |
| `StackPixelCombinerTests` | 6方式の画素値、反復クリッピング、欠損と黒の区別 |

コマンドから1スイートだけ実行する例:

```sh
xcodebuild -project StarStacker.xcodeproj -scheme StarStacker \
  -destination 'platform=macOS,arch=arm64' CODE_SIGN_IDENTITY=- \
  test -only-testing:StarStackerTests/StackPixelCombinerTests
```

実写5枚（7008 × 4672）を原寸で、前景の中央値スタックとフェザーブレンド込みで検証する場合は、Apple Silicon Mac で次を実行する。フィットに使っていない星をワープ後の画像から再測定し、各フレームの P90 が1 px以下であることと、合成後の星像の広がりを確認する:

```sh
xcodebuild -project StarStacker.xcodeproj -scheme StarStacker \
  -destination 'platform=macOS,arch=arm64' -configuration Release \
  ARCHS=arm64 ENABLE_TESTABILITY=YES CODE_SIGN_IDENTITY=- \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=STACK_PERFORMANCE_TEST \
  test '-only-testing:StarStackerTests/StackRegistrationTests/stacksFullSizeSampleWithForegroundProtection()'
```

## 参考

- [Siril: Registration](https://siril.readthedocs.io/en/stable/preprocessing/registration.html): 星の三角形照合と幾何変換。
- [Siril: Dynamic PSF](https://siril.readthedocs.io/en/stable/Dynamic-PSF.html): 局所背景と星像を用いた中心位置測定の考え方。
- [Astropy: mad_std](https://docs.astropy.org/en/stable/api/astropy.stats.mad_std.html): MAD から頑健な残差スケールを推定。
- [Siril: Stacking](https://siril.readthedocs.io/en/stable/preprocessing/stacking.html): 加算型の背景補正、欠損を除いた画素ごとの統合。
- [Astropy: SigmaClip](https://docs.astropy.org/en/stable/api/astropy.stats.SigmaClip.html): 中央値を中心とした反復クリッピングと無効値の除外。
