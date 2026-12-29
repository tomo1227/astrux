# 改善ロードマップ

> 監査日: 2026-12-28。この文書は計画であり、監査では本番コードを変更していない。
>
> 進捗(2026-12-28):
>
> - A01: 修正済み。結果は [image-registration-review.md](./image-registration-review.md)
> - A02: 修正済み。選択肢にはせず既定とした。結果は [raw-processing-review.md](./raw-processing-review.md)
> - A03: 修正済み。歪曲の大きいレンズの実写確認は残っている。結果は [image-registration-review.md](./image-registration-review.md)
> - A04: 修正済み。結果は [stack-algorithm-review.md](./stack-algorithm-review.md)
> - A05: 修正済み。結果は [raw-processing-review.md](./raw-processing-review.md)
> - A06: 修正済み。方式は自動で変えず、画面で知らせる。結果は [stack-algorithm-review.md](./stack-algorithm-review.md)
> - A07: 修正済み。結果は [stack-algorithm-review.md](./stack-algorithm-review.md)
> - A08: 修正済み。既定をBicubicにし、BilinearもUIに残した。結果は [image-registration-review.md](./image-registration-review.md)
> - A09: 修正済み。結果は [stack-algorithm-review.md](./stack-algorithm-review.md)
> - A10: 修正済み。結果は [stack-algorithm-review.md](./stack-algorithm-review.md)
> - A11: 修正済み。結果は [stack-algorithm-review.md](./stack-algorithm-review.md)
> - A12: 修正済み。結果は [stack-algorithm-review.md](./stack-algorithm-review.md)
> - A13: 修正済み。結果は [numerical-analysis.md](./numerical-analysis.md)
> - A14: 修正済み。結果は [numerical-analysis.md](./numerical-analysis.md)
> - A15: 修正済み。放射方向の色ずれは残る。結果は [image-registration-review.md](./image-registration-review.md)
> - A16: 修正済み。結果は [image-registration-review.md](./image-registration-review.md)
> - A17: 修正済み。iPhone・iPadは2のまま。結果は [stack-algorithm-review.md](./stack-algorithm-review.md)
> - A22: 修正済み。監査では現状維持としたが、指定を受けて対応した。結果は [numerical-analysis.md](./numerical-analysis.md)
> - A23: 修正済み。結果は [numerical-analysis.md](./numerical-analysis.md)
> - A24: 修正済み。結果は [numerical-analysis.md](./numerical-analysis.md)
> - A25: 修正済み。結果は [image-registration-review.md](./image-registration-review.md)
> - A20: 修正済み。結果は [image-registration-review.md](./image-registration-review.md)
> - A18: 修正済み。結果は [benchmark-plan.md](./benchmark-plan.md)
> - A19: 修正済み。計算と既定の見た目は変えず、数値の意味を表示値にそろえた。結果は [numerical-analysis.md](./numerical-analysis.md)
> - A21: 修正済み。結果は [stack-algorithm-review.md](./stack-algorithm-review.md)

最初に直すべきなのは、既定の補間がガンマ符号化値に対して行われる問題(A01)である。macOSの既定経路で、星のフラックスを4〜8%失わせることを確認した。iOSも同じ関数を使うが、実機では測っていない。原因と直し方の方向は、実測で確かめてある。次に、RAWの線形化(A02)、歪曲モデル(A03)、色別の背景正規化(A04)を進める。

## 1. 指摘の一覧

全部で25件。Critical 1件、High 5件、Medium 12件、Low 7件。

| ID | 指摘 | 分類 | 優先度 | 確信度 | 詳細 |
| --- | --- | --- | --- | --- | --- |
| A01 | 既定の補間がガンマ符号化値に対して行われる | 数学的に誤っている | Critical | High | [image-registration-review.md](./image-registration-review.md) |
| A02 | RAWがトーンカーブとノイズ除去を通ってからスタックされる | 画質改善の余地がある | High | High | [raw-processing-review.md](./raw-processing-review.md) |
| A03 | 歪曲補正のモデルが固定撮影の幾何と合わない | 数学的に誤っている | High | High | [image-registration-review.md](./image-registration-review.md) |
| A04 | 背景正規化が輝度の加算補正だけで、色と透過率の変化を扱わない | 画質改善の余地がある | High | High | [stack-algorithm-review.md](./stack-algorithm-review.md) |
| A05 | スタック結果の書き出しと後段処理が8bitになる | 画質改善の余地がある | High | High | [raw-processing-review.md](./raw-processing-review.md) |
| A06 | σを使う方式は、枚数が少ないと外れ値を1枚も除けない | 統計的に不適切 | High | High | [stack-algorithm-review.md](./stack-algorithm-review.md) |
| A07 | 地平線用の2方式は背景を約0.27σ暗くする | 統計的に不適切 | Medium | High | [stack-algorithm-review.md](./stack-algorithm-review.md) |
| A08 | 既定の補間はBilinear相当で、星像が広がる | 画質改善の余地がある | Medium | High | [image-registration-review.md](./image-registration-review.md) |
| A09 | 重みが分散の逆数に比例していない | 統計的に不適切 | Medium | High | [stack-algorithm-review.md](./stack-algorithm-review.md) |
| A10 | Percentile Clip Meanの固定幅が非対称で、暗く偏る | 統計的に不適切 | Medium | High | [stack-algorithm-review.md](./stack-algorithm-review.md) |
| A11 | Linear Fit Clipが共通のkを使い、枚数が多いほど捨てすぎる | 統計的に不適切 | Medium | High | [stack-algorithm-review.md](./stack-algorithm-review.md) |
| A12 | ノイズ除去の強さが画像の雑音を見ない固定値になっている | 統計的に不適切 | Medium | High | [stack-algorithm-review.md](./stack-algorithm-review.md) |
| A13 | Blanshanの中央値が黒点後の倍率で再計算されていない | 数学的に誤っている | Medium | High | [numerical-analysis.md](./numerical-analysis.md) |
| A14 | 4096段のヒストグラムでは、深いスタックのMADを測れない | 数値的に不安定 | Medium | High | [numerical-analysis.md](./numerical-analysis.md) |
| A15 | 色ずれ補正が整数画素に限られる | 画質改善の余地がある | Medium | Medium | [image-registration-review.md](./image-registration-review.md) |
| A16 | 三角形照合がDictionaryのハッシュ計算に時間を使っている | 性能改善の余地がある | Medium | High | [image-registration-review.md](./image-registration-review.md) |
| A17 | 画素合成のワーカーが2に制限されている | 性能改善の余地がある | Medium | Medium | [stack-algorithm-review.md](./stack-algorithm-review.md) |
| A18 | テストが、今回見つかった誤りを検出できない | テスト不足 | Medium | High | [benchmark-plan.md](./benchmark-plan.md) |
| A19 | Stretch後の値に、さらにsRGB符号化がかかる | 追加検証が必要 | Low | Medium | [numerical-analysis.md](./numerical-analysis.md) |
| A20 | 大域変換の妥当性判定が、正しい射影変換も棄却する | 追加検証が必要 | Low | Medium | [image-registration-review.md](./image-registration-review.md) |
| A21 | フレーム品質のFWHMがSNRに左右される | 統計的に不適切 | Low | High | [stack-algorithm-review.md](./stack-algorithm-review.md) |
| A22 | 出力のFloat16丸めが、明るく深いスタックで見え始める | 現状維持が適切 | Low | High | [numerical-analysis.md](./numerical-analysis.md) |
| A23 | 8bit入力で雑音が1段より小さいと、中央値系の棄却が不安定になる | 数値的に不安定 | Low | High | [numerical-analysis.md](./numerical-analysis.md) |
| A24 | σの分母がコード内で統一されていない | 統計的に不適切 | Low | High | [numerical-analysis.md](./numerical-analysis.md) |
| A25 | BicubicとLanczos-3に暗いリングの抑制がない | 画質改善の余地がある | Low | Medium | [image-registration-review.md](./image-registration-review.md) |

A22は確認の結果、現状維持とした項目である。A19とA20は、仕様や原因の確認が先に必要になる。

## 2. 優先順位ごとの整理

| 観点 | 該当 |
| --- | --- |
| 1. 数学的な誤り | A01、A03、A13 |
| 2. 数値計算の不安定性 | A14、A23 |
| 3. 画質を損なう問題 | A02、A04、A05、A08、A15、A25 |
| 4. 統計的な問題 | A06、A07、A09、A10、A11、A12、A21、A24 |
| 5. アルゴリズムの改善余地 | A19、A20 |
| 6. 計算速度 | A16、A17 |
| 7. テスト | A18 |
| 現状維持 | A22 |

## 3. 実装の順序

| 段階 | 内容 | 完了の条件 |
| --- | --- | --- |
| 0 | A18のうち、A01・A03・A06・A13を検出するテストを先に書く | 現在のコードで失敗する |
| 1 | A01。変形の前に線形化する | フラックス誤差0.2%以内。時間とメモリの増加を記録 |
| 2 | A13、A14。Stretchの式と統計 | 目標背景との差0.002以内 |
| 3 | A06、A11。枚数とkの案内、Linear Fit専用の係数 | 棄却できない組み合わせが画面で分かる |
| 4 | A02。RAWの線形読込を選択肢として追加し、実写で確かめてから既定にする | 露出系列の直線からのずれが1%以内 |
| 5 | A04、A09。チャンネル別の正規化と1/σ²の重み | 色ドリフトの残りが、フレームのσの10%以下 |
| 6 | A08。Bicubicを既定にする | FWHMの増加が既定で5%以内 |
| 7 | A03。系列共通のk₁を持つ両側モデル | 合成の検証点でP90 0.2px以内、実写で四隅が改善 |
| 8 | A05。16bit TIFF、その後に後段処理を高精度化 | 読み戻しの誤差が16bitの1段以内 |
| 9 | A07、A10、A12、A15〜A17と、Lowの項目 | 各表の検証方法による |

A01を先に直すのは、後の比較の基準になるからである。A04は、線形値での倍率と加算を前提にするのでA02の後に置く。A08は、A01を直す前に行うと、線形化と補間方式の効果が混ざって評価できない。A11でkを5に上げると、10枚で外れ値1枚を除けなくなるので、A06と同時に入れる。

## 4. 追加するテスト

1. 符号化された16bit画像の星を0.5px動かし、総フラックスを確認する(既定を含む全補間)。
2. 基準画像と移動画像の両方に同じ歪曲を与え、推定kと残差を確認する。
3. 全方式について、N=3〜21、k=2.5と3で、外れ値1枚と2枚の棄却の有無を確認する。
4. RGBで違う背景ドリフトと、透過率0.7のコマを正規化する。
5. 中央値0.002、σ=0.0001の暗い画像で、Stretch後の背景が目標値になることを確認する。
6. 小さな合成DNGで、読込値の線形性を確認する。
7. 16bitで書き出して読み戻し、階調数を確認する。
8. ワーカー数を変えて、出力がビット一致することを確認する。

## 5. 変更のリスクとトレードオフ

| 変更 | 良くなること | 失うもの・注意 |
| --- | --- | --- |
| A01 線形化 | フラックスと色の正確さ | 中間画像の分だけメモリが増える(実写RAW 5枚で約7%、時間の差はなし)。明るい星が今より明るく写る |
| A02 RAWの線形化 | 合算としての正しさ、輝度比 | スタック直後の見た目が暗くなる。既存プロジェクトと結果が変わる |
| A03 両側モデル | 広角の四隅 | 星が少ないとkが不安定になる。系列で共有し、改善しなければ使わない |
| A04 尺度の補正 | 色かぶり、薄雲 | 尺度の推定を誤ると雑音を増幅する。倍率に上限が必要 |
| A06 案内の追加 | 誤った期待を防ぐ | 自動で方式を変えると利用者の選択と食い違うので、案内にとどめる |
| A08 Bicubic | 星が細くなる | 背景RMSは5.9e-4から7.2e-4に増える。平滑化が減るため |
| A09 1/σ² | ノイズ低減 | 星像の悪いコマが低雑音なら重くなる。FWHMによる選別と併用する |
| A11 k=5 | 枚数に見合うノイズ低減 | 弱い外れ値が残りやすい |
| A17 ワーカー増 | 約2倍の速度 | メモリと発熱。画質は変わらない |

## 6. 前回監査([docs/audit](../audit/improvement-roadmap.md))から変えた判断

| 前回の項目 | 今回の判断 | 理由 |
| --- | --- | --- |
| F-08 Lanczosの正規化がない | 取り下げ | カーネルが重みの合計で割っている。線形入力でフラックス誤差0.00% |
| F-09・R-09 Drizzleが20%偏る | 取り下げ | 被覆率をアルファに持ち、合成時に割っている。+0.02% |
| F-03・R-04 `peakOffset` のゼロ除算 | 取り下げ | 局所最大の条件から分母は必ず正 |
| F-06 正規方程式が破綻する | 実害なし | 実際の条件数は4.3〜6.2で、QRと同じ精度 |
| S-09 Percentile Clipは数学的な誤り | 統計的に不適切へ変更(A10) | 式はSirilと同じ。問題は固定の非対称な幅 |
| S-07・S-08 棄却の下限 | 枚数を修正(A06) | 前回はk=3。アプリの既定は2.5 |
| S-11 置き換えた外れ値が残る | 原因を修正(A06) | 置き換え後は中央値になる。原因は下限枚数 |
| Linear Fitはドリフト用 | 説明を修正 | 時間順ではなく、昇順に並べた値へ当てている |
| R-08 固定撮影はホモグラフィではない | 取り下げ | 無限遠の星と純粋な回転では厳密に成り立つ |
| R-02 星が多いと検出が漏れる | 現状維持 | 2,000個でもSNR 8〜20の91%を検出 |
| R-10 歪曲モデルは現状維持 | 数学的な誤りへ変更(A03) | 全条件で補正量が0だった |
| RAW-01・RAW-02 線形性が未保証 | 非線形と確認(A02) | 実写で測定した |

`docs/audit` の文書は書き換えていない。両方を残すなら、前回の文書にこの表への案内を付けることを提案する。

## 7. 根拠の一次資料

Siril 1.4.0のソース、AppleのCore Image文書、Sequatorの公式マニュアル、Rosner (1983)、Fruchter & Hook (2002)、Keys (1981)、Hartley & Zisserman (2004)。リンクは各文書の参考文献にある。
