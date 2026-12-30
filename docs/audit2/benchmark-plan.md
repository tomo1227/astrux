# 検証の方法とベンチマーク計画

> 監査日: 2026-12-28。Apple M2 Max(12コア、64GB)、macOS 27.2.1、Swift 6.4.4。

前回の監査は、Pythonで書き直した計算を検証していた。そのため、コードにすでにある正規化を「ない」と判断するなど、実装と違う結論がいくつか入った。今回は本番のSwiftとMetalをそのままコンパイルして呼び、Pythonは正解データの生成と採点だけに使った。

## 1. 再実行の手順

```bash
python3 -m venv /tmp/audit-venv
/tmp/audit-venv/bin/pip install numpy scipy sympy scikit-image rawpy
docs/audit2/verification/build.sh /tmp/astrux-audit      # 約1分
export ASTRUX_HARNESS=/tmp/astrux-audit/bin/harness
cd docs/audit2/verification
/tmp/audit-venv/bin/python gamma_warp.py
```

`build.sh` は `Astrux/` のソースを作業ディレクトリへコピーし、`processing/` と `ImageStackProcessor.swift` の `private` だけを外す。計算の行は変えない。本番のファイルには書き込まない。スクリプトは一時ディレクトリ(`astrux-audit-*`)にデータを書くので、終わったら削除してよい。

| スクリプト | 確かめること | 関係する指摘 |
| --- | --- | --- |
| `gamma_warp.py` | 補間がどの空間で行われるか | A01 |
| `warp.py` | 補間ごとのFWHM、重心、フラックス、雑音 | A08、A25 |
| `geometry.py`、`geometry_model.py distortion\|limit` | 固定撮影の幾何、歪曲、時間の限界 | A03、A20 |
| `longseq.py 14 first [frames]` | 長い系列で採用される枚数。`first` を `middle`、`swap`(アプリと同じ並べ方の中央基準)、`last` に変えると基準の位置を変えられる。`frames` を付けるとコマごとの対応数と誤差 | A16、A20 |
| `quality.py` | 星の明るさとフレーム品質の指標 | A21 |
| `mutations.py <作業ディレクトリ>` | 修正を戻したときにテストが失敗すること | A18 |
| `false_matches.py` | 誤対応が多い組で誤った変換を採用しないこと | A20 |
| `stack_stats.py gauss\|blind\|percentile\|precision\|weights` | 効率、偏り、棄却の下限、丸め、重み | A04、A06、A07、A09、A10、A22、A23 |
| `linearfit_k.py`、`workers.py`、`derivations.py` | 係数、並列化、数式 | A06、A07、A11、A13、A17 |
| `post.py stretch\|denoise\|centroid` | 後段処理、重心、検出、品質指標 | A12、A13、A14、A21 |
| `raw_check.py`、`raw_linearity.py`、`post.py raw`(引数にARW) | RAWの線形性 | A02 |
| `denoise_limits.py` | 淡い星、相関した雑音、星雲でのノイズ除去 | A12 |
| `chroma.py` | 色ずれ補正後の残差と光量 | A15 |
| `ringing.py`、`ringing_rules.py` | 補間の輪、光量、背景の偏り | A25 |
| `registration_speed.py` | 三角形照合の結果の一致と時間 | A16 |
| `e2e.py 15 outliers [方式/補間,…]` | 全工程の画質、時間、メモリ。3番目の引数で条件を絞れる | 全体 |

`results/` のうち名前に `after` が付くもの以外は、修正前の記録である。結果の全文は [verification/results/](./verification/results/) にある。

## 2. 合成データが含む条件

| 条件 | 実施 | 内容 |
| --- | --- | --- |
| Gaussian・Read Noise | 済 | チャンネル別にσを1.2:1:1.4 |
| Poisson Noise | 済 | 緑で6,000電子/単位。別に平均2〜100電子の試験 |
| Hot・Dead Pixels | 済 | 各150画素、センサーに固定 |
| Cosmic Ray | 済 | 1枚25か所、長さ1〜4px |
| 流星・人工衛星 | 済 | 流星1枚、衛星は3枚にまたがる |
| 背景輝度の変動 | 済 | チャンネル別に最大25/15/5% |
| 位置ずれ・サブピクセル・回転 | 済 | 1枚あたり1.37px、−0.61px、0.0002rad |
| 周辺の歪曲 | 座標だけ | 画像は作らず、星の座標で評価 |
| 色チャンネルのずれ | 済 | 画面全体で一定のずれだけ。`chroma.py` |
| 周辺の星像の変形(コマ、非点) | 未実施 | 棄却と重心への影響を見る |

## 3. 評価指標

RMSE、MAE、PSNR、SSIM、背景RMS、背景の偏り、FWHM、重心誤差、フラックス誤差、微光星のフラックス比、残存アーティファクト率、時間、メモリを出力する。SNRは、背景RMSと微光星のフラックス比のばらつきで代用した。PSNRとSSIMは順位付けに使わない。実際、平滑化の強い既定の補間はSSIMが高い(0.961、Lanczos-3は0.932)が、FWHMとフラックスでは劣る。

## 4. 性能の実測

| 項目 | 結果 |
| --- | --- |
| 1536×1024・15枚の全工程 | 16.8〜19.2秒、最大メモリ約1.1GiB(Drizzle 2×は1.5GiB) |
| 位置合わせの負荷 | 三角形照合の辞書探索が最多(A16) |
| σクリップ、1200×900・20枚 | 1/2/4/8ワーカーで2.40/1.35/0.95/0.66秒 |
| Winsorized、同条件 | 3.25/2.16/1.25/0.82秒 |

時間は、位置合わせ、正規化、合成、描画を合わせた値である。既存の `benchmarks/benchmark-10.csv` では、RAW 10枚の合成がMean 8.7秒、σクリップ17.8秒、Winsorized 68.4秒だった。

GPUへの移行は、画素ごとに独立したσクリップなら技術的に可能である。ただし、N枚分の画素をGPUへ同時に渡すメモリと、CPUと同じ棄却結果になるかの検証が必要になる。先にA17のワーカー数を試すほうが、結果を変えずに済む。

## 5. これから行う検証

| 順 | 検証 | 合格の基準(提案) |
| ---: | --- | --- |
| 1 | A01の修正前後を、符号化画像で比較 | 総フラックス誤差0.2%以内、時間とメモリの増加を記録 |
| 2 | 露出だけを変えたRAWを3機種以上で比較 | 平均値と露光時間の直線からのずれが1%以内 |
| 3 | iOS実機で、同じRAWの読込結果を比較 | macOSとの差を記録 |
| 4 | 実写の広角・長時間系列で両側モデルを試す | 四隅のP90残差が0.5px以内 |
| 5 | 乱数の種を10以上に増やしたe2e | 方式間の差に信頼区間を付ける |
| 6 | 24〜33MPのRAWで、ワーカー数2/4/8を比較 | 出力の一致、最大メモリ、熱による低下 |

## 6. 今回の限界

- e2eの乱数の種は1つである。方式間の数%の差は判断に使えない。
- 合成した星はガウス形で、実際の収差、薄雲、またたきを含まない。
- 歪曲係数は仮定値である。
- 性能は1台のMacだけで測った。
- `Statistical Analysis`、`Scientific Visualization`、`Optimize for GPU` のSkillは、このリポジトリに入っていなかった。`statsmodels`、`scientific-critical-thinking`、`sympy`、`astropy` のSkillを参照した。グラフは作成していない。

### A18 テストが、今回見つかった誤りを検出できない

> **対応済み(2026-12-29)**: roadmapの8項目をすべてテストにした。多くは各指摘の修正と一緒に入っており、今回は、符号化された星を全補間で動かしたときの総フラックスと、色ドリフトと薄雲を含む8枚を全工程に通す試験([StackPipelineTests.swift](../../AstruxTests/StackPipelineTests.swift))を加えた。
> 検証方法に挙げた「修正前のコードで失敗する」ことは、修正を元の誤りに戻したコピーで確かめた。25件の誤りを、対応するテストがすべて検出した。手順は `verification/mutations.py`、結果は [a18_after.txt](./verification/results/a18_after.txt)。A16は結果を変えない高速化なので対象に含めていない。
>
> | roadmapの項目 | テスト |
> | --- | --- |
> | 1 補間とフラックス | `movingAnEncodedStarKeepsItsLight` |
> | 2 両側の歪曲 | `LensDistortionTests` |
> | 3 棄却の下限枚数 | `StackRejectionTests` |
> | 4 色ドリフトと透過率 | `keepsColorAndStarLightThroughDriftAndHaze` |
> | 5 暗い画像のStretch | `measuresTheNoiseOfDarkStacks` |
> | 6 合成DNG | `stacksRawValuesInProportionToSensorLevels` |
> | 7 16bitの書き出し | `exportsKeepSixteenBits` |
> | 8 ワーカー数 | `workerCountDoesNotChangeASingleBit` |

| 項目 | 内容 |
| --- | --- |
| 対象 | `AstruxTests/StackingTests.swift`、`ImageStretchTests.swift` |
| 問題 | 補間の輝度保存テストは一定値の画像だけを使い、既定の `.automatic` を含まない。両側歪曲、RAWの線形性、棄却の下限枚数を確かめるテストもない |
| 根拠 | 一定値の画像では Σwᵢ g(c)=g(c) なので、ガンマ空間の補間でも必ず合格する。実写RAWのテストは環境変数がないと実行されない |
| 影響 | A01〜A06を直しても、後の変更で戻ったことに気づけない |
| 改善案 | roadmapに挙げた8項目を追加する |
| 代替案 | 合成DNGを同梱し、RAWの試験を常時実行する |
| 検証方法 | 修正前のコードで失敗し、修正後に合格することを確認する |
| 優先度 | Medium |
| 確信度 | High |
| 分類 | テスト不足 |

## 7. 参考文献

- [Astropy](https://docs.astropy.org/en/stable/)、[scikit-image](https://scikit-image.org/docs/stable/api/skimage.metrics.html)、[SymPy](https://docs.sympy.org/latest/)
- Kassis, T., Agarwal, V., He, Y., Patel, D., Brueckner, A. M. (2026). Scientific Agent Skills. [arXiv:2609.00065](https://doi.org/10.48550/arXiv.2609.00065)(書誌はSkillの記載による。arXivでの照合はできなかった)
