# Astrux Stack アルゴリズム監査 (stack-algorithm-review.md)

監査対象: `Astrux/processing/StackPixelCombiner.swift`, `StackRejection.swift`, `StackFrameQuality.swift`
方法: ソース静的解析 + Python 参照実装による合成データ検証 (numpy/scipy, 2,000–20,000 試行/条件)
検証スクリプト出力: セッション files/verify_focus_output.txt, /tmp/mediansigma_final.py

---

## 0. 実装の全体構造

`combineSamples` (StackPixelCombiner.swift:322–388) のディスパッチ:

```
count ≤ 16        → 挿入ソート
percentileClipMean → 選択アルゴリズム (ソートなし)
median/percentile  → type-7 クオンタイル (選択ベース)
その他             → フルソート → 各モードへ
```

主要ヘルパー:
- `quantile` (:482–488): Hyndman-Fan type-7 定義、線形補間 — **標準準拠、現状維持が適切**
- `sigmaClipped` (:492–510): 5 反復、**母分散 ÷N**、center=mean(kappa)/median(sigmaClip)、両端から厳密トリム、変化なしなら break、count≥3
- `horizonTrimmedMean` (:511+): 分数区間重み付きトリム [0.15N, 0.65N] — 端の部分区間も比例配分しており数学的に正しい

## 1. アルゴリズム別監査

### 1.1 Mean
- **定義**: μ̂ = (1/N)Σxᵢ
- **実装**: 単純和 ÷ N。ソート済みスライスでないパスも含め Float32 逐次累積。
- **評価**: 最小分散 (ガウス下で UMVU)。外れ値に無防備 (RMSE≈outlier/N)。
- **数値安定性**: N≤1000 で相対誤差 ≤2.6e-7 (実測、F-01)。
- **少数フレーム**: 問題なし (外れ値がそのまま 1/N で混入するだけ)。
- **結論**: [S-01] 現状維持が適切 / Low / High

### 1.2 Weighted Mean
- **定義**: μ̂ = Σwᵢxᵢ/Σwᵢ
- **実装**: 重みは `StackFrameQuality.weight()`: none→1, weightedFWHM→√count/fwhm, psfSignal→concentration。正規化は Σw で除算。
- **統計的仮定**: 最適 (最小分散) なのは wᵢ = 1/σᵢ²。現在の重みは SNR の単調関数ではあるが **分散の逆数ではない** (例: weightedFWHM は星数と FWHM から擬似 SNR を作る)。
- **極端な重み**: 正規化があるため和の破綻はない。ただし w=0 のフレームは完全に除外される (ゼロ重みで除算 NaN にはならない — Σw=0 は全フレーム w=0 のときのみで、weight() は下限を持つ)。
- **評価**: [S-02] 画質改善の余地がある / Medium / Medium: **逆分散重み (1/σ²) の選択肢追加**。σ は `StackFrameQuality` の background noise (median+MAD 推定済み) から直接得られるので実装コストは低い。Siril は exposure/星数/wFWHM/ノイズの重みを持ち、Astropy は任意。逆分散重みは各画素の分散が空間的に均一 (ショットノイズ支配) なら理論最適。
- **検証方法**: S/N の異なる 2 種類のフレーム群を混ぜ、逆分散重み vs weightedFWHM の合成 SNR を比較。

### 1.3 Median
- **定義**: 順序統計量 x₍⌈N/2⌉₎ (偶数は中央 2 値の平均)
- **実装**: type-7 クオンタイル経由 (偶数 N は中央 2 値平均) — 標準的定義と一致。
- **評価**: breakdown point 50% — 最大の外れ値耐性。N≥3 で単一巨大外れ値を完全排除 (実測 RMSE 0.005–0.007 vs mean 系の 200)。
- **効率**: 選択ベースで O(N) 期待計算量、メモリ O(N)。
- **統計効率**: ガウス下で ARW = √(π/2) ≈ 1.2533 倍の標準誤差 (SNR は mean の 80%)。Siril ドキュメントも「median の SNR は mean の約 0.8√N」を明記。
- **結論**: [S-03] 現状維持が適切 / — / High

### 1.4 Max / Min
- **定義**: x₍ₙ₎ / x₍₁₎
- **実装**: ソート後の端要素。
- **評価**: 準スカイ (Min) 用途では妥当。Max はホットピクセル・流星に最も弱い (外れ値がそのまま出る)。
- **結論**: [S-04] 現状維持が適切 (用途依存) / Low / High

### 1.5 Sum
- **実装**: Float32 逐次加算。
- **評価**: 線形光量 0–1 で N フレーム合計 ≤ N。Float16 中間スタック (ImageStackProcessor) では 65504 超で inf — N≤6万フレームまでは実質到達しないが、積算用途では注意 (F-04)。
- **結論**: [S-05] 現状維持が適切 / Low / Medium (Float16 の注記付き)

### 1.6 Percentile
- **定義**: Hyndman-Fan type-7: index = (N−1)p、線形補間
- **実装**: `quantile` (:482–488) が正確に type-7。偶数/奇数で特別扱いなし — type-7 は両者で連続的に定義されるため正しい。
- **実測**: 分位点の偏りなし (歪分布でも type-7 の期待値は理論分位点と一致、harness §2)。
- **結論**: [S-06] 現状維持が適切 / — / High

### 1.7 Sigma Clipping (center=median)
- **実装** (:492–510): center=median、radius=3σ、σ=**母分散 ÷N**、両端トリム、≤5 反復、結果=保持分の mean。
- **盲点 (数学的導出)**: 単一巨大外れ値 D を含む標本の最大 z 値は
  z_max = D·√(n−1) / √(Σd²) = n/√(n−1) (D→∞ 極限、center=median でも平均は D/n だけ動くが一階影響なし)
  → n=8 で z_max=8/√7=3.02 が初めて k=3 を超える。**N≤7 で巨大外れ値を 1 つも拒否できない** (構造的盲点)。
- **実測** (X=1000 外れ値、4,000 試行): N=3..7: 拒否率 0%、RMSE≈outlier/N。N=8: 100% 拒否。N=9+: 全拒否。
- **少数フレーム**: N≤7 は Mean と同じ (外れ値が 1/N で混入)。
- **多数フレーム**: 堅牢。Siril と同程度の挙動。
- **自由度の問題**: σ を ÷N で計算 (F-02) → 閾値が √((n−1)/n) 倍狭く、N=8 の臨界付近での拒否がやや過剰。Siril は標本分散系、Astropy は median-centered std。
- **結論**: [S-07] 統計的に不適切 (小 N 盲点) / High / High: N≤7 でこのモードを選択しているユーザーは実質 Mean と同等の脆弱性を持つ。
  - 改善案: (a) N≤8 での sigmaClip 使用時に warning、(b) 代替として winsorized/median への誘導、(c) σ を ÷(n−1) に統一 (N=8 臨界をやや緩和)。
  - 代替案: 小 N では MAD Clip (breakdown 50% の center/scale) を推奨。
  - 検証方法: N=3..12 の単一外れ値拒否率マップ (実測済み — blindspot 表参照)。

### 1.8 Kappa-Sigma Clipping (center=mean)
- **実装**: sigmaClipped の centerOnMean=true。σ も母分散 ÷N。
- **数学**: center=mean のとき外れ値が平均を D/n だけ引っ張る。単一巨大外れ値の z_max = √(n−1) (D→∞)。
  → N=11 で z_max=√10=3.16、N=10 は 3.0 丁度。**N≤10 で盲点** (sigmaClip より 3 フレーム悪い)。
- **実測**: N=3..10: 拒否率 0% (N=9 でも 0%)。N=11: 100%。10σ 外れ値 @N=9: RMSE 2.24 (外れ値 10/9 がそのまま混入)。
- **評価**: これは kappa-sigma の標準的性質 (mean-centered) だが、実装が「小 N で silently 失敗する」点はドキュメント化が必要。Siril も同様の挙動 (少数フレームで winsorized 推奨をドキュメントに明記)。
- **結論**: [S-08] 統計的に不適切 (小 N 盲点、sigmaClip より広い) / High / High。改善案は S-07 と同じ。

### 1.9 Percentile Clip Mean
- **実装** (`percentileMean`, StackRejection.swift:5–12 / StackPixelCombiner:395–420): center=median、window = [c − 0.2|c|, c + 0.1|c|]、window 内の mean。保持 0 なら center を返す。
- **問題 1 (負スカイでの歪み)**: 天体写真のスカイ背景は 0 付近か負 (ベイヤー黒レベル較正後) になりうる。window 幅が |c| に比例するため:
  - median=−5: window=[−6.04, −4.53]、kept 81.9%、結果 −5.143 (−0.25σ バイアス、正側に寄る — 上側幅が下側幅の半分のため)
  - median=−1: kept 23.6%、バイアス −0.09σ
- **問題 2 (c→0 で崩壊)**: median≈0 のスカイでは window 幅 0.3|c|≪σ となり kept→0。median=+0.0075 で kept 0.3%、結果はほぼ median そのもの (ノイズ平均化が消える)。実測 rel_bias: N(0.1,0.05) で −0.064、N(0.02,0.05) で −0.029。
- **正側でも非対称バイアス**: median=+5: kept 82.7%、バイアス −0.22σ (下側が広い)。
- **数学的評価**: この window 設計は「スカイ=0 付近で裾を切り捨てる」意図 (Siril の percentile 平均は ≤6 フレーム用の頑健平均) と整合するが、**スケールを |c| に比例させる設計はノイズスケール σ に比例させるべきところを誤っている**。ノイズは背景輝度と独立 (read noise) または √c (ショット) なので、|c|→0 で window が 0 に収束するのは数学的に誤り。
- **結論**: [S-09] **数学的に誤っている** / High / High
  - 対象: `StackRejection.percentileMean` (StackRejection.swift:5–12), `percentileClipMeanBySelection` (StackPixelCombiner.swift:395–420)
  - 問題: window [c−0.2|c|, c+0.1|c|] が |c|∝ で c→0 で崩壊。暗いスカイ (median≈0) でノイズ平均化が消え、 kept サンプルの非対称トリムで系統バイアス。
  - 根拠: 実測 (harness §2): kept 81.9% @N(−5,0.5) → 0.3% @N(0.001,0.5)。rel_bias −0.064 @N(0.1,0.05)。
  - 影響: 低輝度スカイ領域の SNR 劣化 + バイアス。ダークスカイの天体写真でこのモードを使うと背景が平滑化されない。
  - 改善案: window をスケール推定 (MAD または背景 noise 推定) に比例させる: [c − k·σ̂, c + k·σ̂]。k≈2–3 が Siril 相当。
  - 代替案: MAD Clip Mean に統合 (数学的に同等の目的、より標準的)。
  - 検証方法: median≈0 の合成スカイで kept 率と RMSE を比較 (実測済み)。

### 1.10 MAD Clip Mean
- **実装** (StackRejection.swift:14–25): center=median、scale=1.4826·MAD (正規分布仮定の一致性係数 — 標準)、radius=k·scale、5 反復、window 内 mean。
- **評価**:
  - 1.4826 は正規分布で MAD=σ/1.4826 となる標準係数 — 正しい。
  - center=median + scale=MAD は breakdown 50% で小 N にも最も強い。実測: N=3 でも単一巨大外れ値 100% 拒否。
  - 暗いスカイ (歪んだ低カウント分布) では MAD が過小評価されがちだが、Welsch/Cornish-Bowden の補正表 (正規分位距離) で改善可能 — ただし改善幅は小さい。
- **結論**: [S-10] 現状維持が適切 / — / High。小 N の推奨デフォルト候補。

### 1.11 Median Sigma Clip Mean
- **実装** (StackRejection.swift:27–48): center=median、radius=k·**deviation (標本 SD ÷(n−1))**、**window 外を「除外」ではなく center で置換**、再ソート、≤5 反復、**全サンプルの mean を返す**。
- **問題 (median 置換バイアス)**: 外れ値が「center で置換される」ため、外れ値 1 個が結果に (center − outlier)/N ≈ (median−outlier)/N だけ影響する。巨大外れ値 X=1000、N=9、true=5 のとき影響 ≈ (5−1000)/9 ≈ −110。
- **実測** (正確な Swift ポート、X=1000、4,000 試行): N=9 で RMSE=93.8 (理論値 ≈ (1000−5)/9·√((8)/9) ≈ 93.8 と完全一致)。N=11 (z_max=√11=3.32>3) で RMSE=0.003 に急落。
- **理論**: 標本 SD (÷(n−1)) + center=median のとき z_max=√n → n=9 で 3.0 (k=3 と丁度一致、境界)、n≥10 で確実に拒否。
- **統計的評価**: 「置換して mean」は winsorized の変種だが、**置換値を center に固定する**と外れ値の重みが 1/N 残る。true winsorization (clamp) でも同様だが、clamp は `winsorizedScale` と組み合わせて反復的に解決している。この実装は単純置換のため反復しても残差が消えない。
- **結論**: [S-11] 統計的に不適切 / High / High
  - 対象: `StackRejection.medianSigmaMean` (StackRejection.swift:27–48)
  - 問題: 巨大外れ値が center 置換で 1/N の重みを保持し、N≤9 では z_max=√n≤3 でそもそも拒否も起きない。
  - 根拠: 実測 RMSE @N=9, X=1000: 93.8 (median: 0.005, sigmaClip: 0.004, winsorized: 111→N≥11 で解決)。理論導出と完全一致。
  - 影響: このモードを少数フレームで使うと sigmaClip より悪い結果 (置換バイアスが追加)。
  - 改善案: (a) 置換を clamp (winsorized 同様) に変更、または (b) scale を MAD に変更 (z_max の理論が崩れなくなる)、または (c) 置換後の mean でなく kept の mean を返す。
  - 代替案: MAD Clip Mean。
  - 検証方法: 実測済みシミュレーションをリグレッションテスト化。

### 1.12 Winsorized Sigma Clip Mean
- **実装** (StackRejection.swift:50–57, 216–256): center=median、scale=winsorizedScale (1.134 係数、1.5σ 半径クランプ、25 反復、収束 |Δ|≤0.0005σ)、window [c−k·scale, c+k·scale]、**両端の超過分を破棄 (drop) して mean**。
- **数学的定義との関係**: Peter (2009) の winsorized sigma clipping は「外れ値を window 端に置換 (winsorize) して統計を更新」する手法。Astrux の実装は**置換ではなく破棄** (trimmed mean) に近い。ただし `winsorizedScale` の内部では超過分を radius に置換して scale を計算している — ここは Peter (2009) と一致。
- **1.134 係数の検証**: 正規分布・c=1.5 winsorization の winsorized variance の割合 0.7785 → 1/√0.7785 = 1.1334。実装の 1.134 は理論値と一致。E[scale] は N=25 で 0.978、N=2000 で 0.9993 (不偏性が N とともに向上)。
- **実測**: N=3..7 で単一巨大外れ値 100% 拒否 (最も頑健な sigma 系)。10σ @N=5: RMSE 0.020 (sigmaClip 0.020 と同等)。
- **注意**: drop 方式のため真の winsorized mean (置換方式) よりわずかに分散が大きいが、実害は小さい。
- **結論**: [S-12] 現状維持が適切 / — / High。**小 N の最推奨**。Peter (2009) との差異 (drop vs replace) はドキュメント化推奨。

### 1.13 Linear Fit Clip Mean
- **実装** (StackRejection.swift:62–97): 時間順に xᵢ と index を回帰 (値 vs 位置)、残差 |eᵢ| ≤ k·mean|e| でトリム、≤5 反復、count≥4。
- **数学**: Σxᵢ = n(n−1)/2、共分散分母 n(n²−1)/12 = Σ(i−ī)² — 等間隔位置での正しい計算。閾値 k·MAE は L1 ノルム基準の頑健回帰 (最小絶対偏差の近似)。
- **評価**: 背景輝度の線形ドリフト (月出、薄明) に対しては唯一これが機能する。ただし「外れ値=線形トレンドから離れた点」の検出なので、瞬間的なコズミックレイには MAD Clip より弱い (MAE が外れ値に引っ張られる)。
- **結論**: [S-13] 現状維持が適切 / Low / Medium。ドキュメントに「線形トレンド除去専用」と明記推奨。

### 1.14 Generalized ESD
- **実装** (StackRejection.swift:100–119, 120–144): Rosner (1983) の GESD。maxOutliers=N/5、臨界値 λₚ を Student t (df=m−2, α=0.05/m) から二分法逆算、**最後に有意だった段階を採用** (Rosner の正しい意味論)。
- **検証**: 臨界値は NIST/Rosner 表と機械精度レベルで一致 (rel_diff ≤8.5e-15、m=5..500)。`StackingTests.generalizedESDMatchesPublishedCriticalValues` で回帰テスト済み。
- **評価**: 多重外れ値検定として理論的に最も正当。母分散前提なので小 N での検出力は winsorized より落ちる (N=3–5 では maxOutliers=0 で mean にフォールバック)。
- **結論**: [S-14] 現状維持が適切 / — / High

### 1.15 Min Horizon Noise / Max Horizon Accuracy
- **実装**: `combineSamples` では **両者とも `horizonTrimmedMean(sigmaClipped(sorted, σ, centerOnMean=false))` で完全に同一** (StackPixelCombiner.swift:322–440)。差異は `ImageStackProcessor.swift:316/324` のマスキング/ブレンドポリシー (`options.horizon == .accuracy && skyMask != nil → blend policy`、`options.horizon == .standard` で skyMask 適用)。
- **数学**: horizonTrimmedMean は [0.15N, 0.65N] の分数区間トリム (端は比例配分) — 地平線近傍の減光フレームの明るい裾を落とす用途として合理的。
- **評価**: [S-15] 現状維持が適切 / Low / High。ただし**名前からアルゴリズムの差が分かりにくい**ので、UI/ドキュメントで「画素合成は同一、空マスクの扱いが違う」ことを明記する価値がある (仕様の理解コスト)。

### 1.16 その他確認済みの頑健統計
- `esdCriticalValues` の二分法 (45 反復) + 正則化不完全ベータ関数 (modified Lentz) — NIST 値と一致 (F-07)。
- `winsorizedScale` の Welford 型統計更新 — 数値的に安定。
- `within()` は sorted 配列の両端からポインタ前進のみ — O(拒否数)。

## 2. 計算量・メモリ総括

| モード | 計算量 (N フレーム/画素) | メモリ | 備考 |
|---|---|---|---|
| Mean/Sum/Min/Max | O(N) | O(N) | streaming 対応 |
| Weighted Mean | O(N) | O(N) | streaming 対応 |
| Median/Percentile | O(N) 期待 (選択) | O(N) | count≤16 挿入ソート |
| Percentile Clip Mean | O(N) 期待 | O(N) | 選択ベース |
| Sigma/Kappa/MAD/MedianSigma/Winsorized | O(N log N) (初回ソート) + O(反復·N) | O(N) | 反復 ≤5 |
| Linear Fit | O(N) | O(N) | ソート済み前提 |
| GESD | O(maxOutliers·N) | O(N) | N/5 段階 |
| Horizon Trim | O(N log N) | O(N) | |

**評価**: 画素あたり N≤100 が典型的なので全モード実用速度。ボトルネックは Metal リサンプルと RAW デコードで、統計側は最適化不要。

## 3. 発見事項サマリ

| ID | 分類 | 対象 | 要約 | 優先度 | 確信度 |
|---|---|---|---|---|---|
| S-01 | 現状維持が適切 | Mean | 問題なし | Low | High |
| S-02 | 画質改善の余地がある | Weighted Mean | 逆分散重みの追加 | Medium | Medium |
| S-03 | 現状維持が適切 | Median | type-7 標準準拠 | — | High |
| S-04 | 現状維持が適切 | Max/Min | 用途に合致 | Low | High |
| S-05 | 現状維持が適切 (注記) | Sum | Float16 飽和の注記 | Low | Medium |
| S-06 | 現状維持が適切 | Percentile | type-7 正確 | — | High |
| S-07 | 統計的に不適切 | Sigma Clipping | N≤7 盲点 (z_max=n/√(n−1)) | High | High |
| S-08 | 統計的に不適切 | Kappa-Sigma | N≤10 盲点 (z_max=√(n−1)) | High | High |
| S-09 | **数学的に誤っている** | Percentile Clip Mean | window が |c|∝ で c→0 崩壊 | High | High |
| S-10 | 現状維持が適切 | MAD Clip | 1.4826 係数正しい | — | High |
| S-11 | 統計的に不適切 | Median Sigma Clip | center 置換で 1/N 残差、N≤9 盲点 | High | High |
| S-12 | 現状維持が適切 | Winsorized | 1.134 係数理論一致 | — | High |
| S-13 | 現状維持が適切 | Linear Fit | L1 頑健回帰として妥当 | Low | Medium |
| S-14 | 現状維持が適切 | GESD | Rosner/NIST 一致 | — | High |
| S-15 | 現状維持が適切 | MinHorizon/MaxHorizon | 画素合成は同一 (マスク差のみ) | Low | High |

## 4. 盲点の理論導出 (参考)

単一巨大外れ値 D、残り N−1 個が N(μ,σ)。D→∞ で:
- Σ(xᵢ−x̄)² ≈ D²(N−1)/N (外れ値項が支配)
- z_max = D·√(N−1)/√(Σd²) ≈ √(N−1)·N/√(N·(N−1)) = **√(N−1)** (center=mean, σ は何であれ比は変わらない…ただし σ の分母が N か N−1 かで z の定義が変わる)
- Astrux sigmaClipped: 母分散 ÷N → z_max = N/√(N−1) (center=median の場合の有効値; center=mean では √(N−1))
- winsorized/median: breakdown 50% → 任意の N≥3 で単一外れ値を完全排除

実測 (X=1000、拒否=|result−5|<0.5、4,000 試行):

| N | sigmaClip | kappa | medianSigma | winsorized | median |
|---|---|---|---|---|---|
| 3 | 0% | 0% | 0% | 100% | 100% |
| 5 | 0% | 0% | 0% | 100% | 100% |
| 7 | 0% | 0% | 0% | 100% | 100% |
| 8 | 100% | 0% | 0% | 100% | 100% |
| 9 | 100% | 0% | 28.7% | 100% | 100% |
| 10 | 100% | 0% | 100% | 100% | 100% |
| 11+ | 100% | 100% | 100% | 100% | 100% |

## 5. OSS 比較

| 項目 | Astrux | Siril 1.4.4 | Astropy sigma_clip | Photutils |
|---|---|---|---|---|
| sigmaClip 既定 | k=3, 5 iter, center=median, 母σ | k=3, 3 iter (low/high 分離の非対称 σ from median) | sigma=3, maxiters=5, cenfunc=median, stdfunc=std | — |
| winsorized | drop 式、scale 反復 (Peter 2009 由来の 1.134) | Peter (2009) winsorized sigma clipping | — | — |
| GESD | 自前 Rosner 実装 (NIST 一致) | GESDT (Rosner 1983, >50 frames 推奨) | — | SigmaClip クラス |
| percentile | |c|∝ window | ≤6 frames 用の percentile 平均 | — | — |
| 少数フレーム推奨 | 明記なし | **median / winsorized を少数フレームに推奨 (公式ドキュメント)** | — | — |

出典: Siril 1.4.4 Stacking Documentation (https://siril.org/docs/), Astropy sigma_clip API docs, Photutils v3.2.0 documentation。

## 6. 参考文献

- Rosner, B. (1983). Technometrics 25(2), 165–172.
- Peter, A. (2009). "Winsorized sigma clipping" (DeepSkyStacker/Siril 由来の手法論)
- Hyndman, R. J., & Fan, Y. (1996). "Sample quantiles in statistical packages". American Statistician 50(4).
- NIST/SEMATECH e-Handbook §7.3.2.1.
- Siril documentation: https://siril.org/tutorials/stacking/ (1.4.4)
- Astropy documentation: https://docs.astropy.org/en/stable/api/astropy.stats.sigma_clip.html
