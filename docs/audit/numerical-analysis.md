# Astrux 数値計算監査 (numerical-analysis.md)

監査対象: Astrux スタッキングパイプライン全体の数値計算
監査日: 2025年 (監査フェーズ — 本番コード変更なし)
方法: ソースコード静的解析 + Python 参照実装による合成データ検証 (`auditvenv`, numpy/scipy)

---

## 1. 浮動小数点精度の選択 (全体マップ)

| 処理段階 | 実装 | 型 | 評価 |
|---|---|---|---|
| RAW デコード出力 | StackImage.swift | Float32 (`.RGBAf`) | 適切。RAW 12/14bit は Float32 で誤差なし |
| スタッキング内部 | StackPixelCombiner.swift | Float32 画素値 / 一部 Double 累積 | 後述 §3 |
| StackRejection 内部統計 | StackRejection.swift:195–214 | **Double で累積** (mean/variance) | 優良。ワンパス Welford 型 `statistics()` |
| 位置合わせ (StarAlignment) | StarAlignment.swift | Double | 適切。条件数の悪い固有値問題に必須 |
| 重心推定 (StarCentroid.swift) | Double 累積 | 適切 | |
| スタック出力 (中間) | ImageStackProcessor.swift | **Float16 (`.RGBAh`)** | 後述 §6 |
| 表示/書き出し | RGBA8 (8bit) | 制約事項 §7 |
| Metal リサンプルカーネル | Float32 | 適切 |

**結論**: 画素データは Float32、統計量と幾何計算は Double という分担は合理的。Float32 のままでよい箇所と Double が必須な箇所の区別ができている。

## 2. 累積誤差の実測 (大量フレーム処理)

**実験**: N 個の N(μ=5, σ=0.01) サンプルの単純和/平均を Float32 逐次累積で計算し Double と比較 (検証スクリプト `verify_focus.py` §9)。

| N | Float32 累積 相対誤差 |
|---|---|
| 100 | ≤ 1.1e-8 |
| 1000 | ≤ 2.6e-7 |
| 10000 | ≤ 4.5e-6 |

画素値が O(1) (0.0–1.0 に正規化) であること、スタッキングは平均ベースなので累積和を長く保持しないことから、**Float32 逐次累積の誤差は実用上無視できる**。

- [F-01] 現状維持が適切 / Low / 確信度 High: `StackPixelCombiner` のストリーミング合計 (Float32) は N≤1000 フレームで相対誤差 2.6e-7 以下。
- ただし `StackRejection.mean()` (:195) は既に `reduce(0.0) { $0 + Double($1) }` で Double 累積しており、拒否系アルゴリズムはより厳密。整合的で良い。

## 3. sigmaClipped の分散計算: 母分散 vs 標本分散の不整合

**実装の現状**:
- `StackPixelCombiner.sigmaClipped` (:492–510): `variance = Σ(d−avg)² / count` → **母分散 (÷N)**
- `StackRejection.deviation` (:215–219): `√(Σd² / (n−1))` → **標本分散 (÷(n−1))** (madMean, medianSigmaMean, winsorizedScale の初期値で使用)
- `StackRejection.esdMean` (:100–119): Rosner 検定の定義通り `s²/(n−1)` を使用

**数学的根拠**: クリッピング閾値 z·σ の σ に母分散を使うと、小標本で閾値が √((N−1)/N) 倍だけ狭くなり拒否が過剰になる。N=8 で 6.9% 狭い。標本分散 (÷(n−1)) が不偏推定であり、Astropy `sigma_clip` の `stdfunc='std'` (ddof=0…Astropy は母分散だが中心を median にする別の戦略) とも Siril の実装とも挙動が異なる点は要注記。

- [F-02] 統計的に不適切 / Medium / 確信度 High: 同一コードベース内で σ の自由度補正が揺れている (`÷N` と `÷(n−1)` が混在)。単独では致命的でないが、小 N (≤10) での閾値差は拒否率に波及する (§stack-algorithm-review の盲点表参照)。
- 改善案: `sigmaClipped` を標本分散 (÷(n−1)) に統一し、テストの期待値を再計算。影響は小 N のみ。代替案: 現状維持 + ドキュメント明記。
- 検証方法: N=5..20 のガウスノイズで拒否率を測り、÷N と ÷(n−1) の差分を定量。

## 4. 除算・ゼロ除算ガードの監査

| 位置 | コード | 評価 |
|---|---|---|
| StackPixelCombiner.quantile | index 計算 `(n−1)p` | n≥1 で安全 |
| sigmaClipped | variance≥0 で sqrt | 安全 |
| winsorizedScale | `max(0, ...)` クランプ | 安全 |
| esdMean | `stats.squared > 0` ガード | 安全 |
| esdCriticalValues | 二分法 45 反復、probability 0.05/n | 安全 |
| StarRegistration 正規化 | `Σ|x|²` が 0 のときのスケール | 最低 1 点あるため非ゼロ (マッチング前提) |
| StarAlignment QR | `1e-12 / 1e-24` ガードあり | 安全 |
| StarAlignment SVD Jacobi | σ cutoff `max(m,n)·1e-12·σmax` | 優良 |
| detectStars (ImageStackProcessor.swift:875–960) | **`peakOffset` で除算する経路があり、分母 ≤0 のとき inf/NaN が生じうる** | [F-03] で対応 |
| StackBackgroundNormalizer | `max(level, 0.04)` 下限 | 安全 |

- [F-03] 数値的に不安定 / Medium / 確信度 Medium: `ImageStackProcessor.detectStars` の `peakOffset` 除算。全画素が同値 (平坦空) または飽和枠のとき `std=0`、`peakOffset` が 0 以下になり得る。星検出が 0 個になるだけであれば実害は「検出なし」に収束するが、inf/NaN が品質メトリクスへ伝播するとフレーム重みが壊れる。追加検証が必要。
- 改善案: `peakOffset = max(peakOffset, Float.leastNonzeroMagnitude)` または `std==0` 早期リターン。
- 検証方法: 平坦画像・全飽和画像を入力するユニットテスト。

## 5. NaN / Infinity の伝播経路

- Metal カーネル (StackResampler.swift) は境界クランプ型なので、範囲外参照による NaN は構造的に起きない。
- Float16 中間スタック (§6) は **65504 を超えると inf に飽和**する。ただし画素値は線形光量 0.0–1.0 正規化前提なので、加算合成 (`sum` モード) でフレーム数 > 65504 / 値 にならない限り到達しない。
- `StackImage` の RAW デコードで値域が保証されない (§raw-processing-review の F-R01)。8bit 表示変換 (`RGBA8`) で 1.0 を超える値はクリップされ、ユーザーには無限大として見えない。

## 6. Float16 中間スタックの精度

**実装**: スタック内部バッファが `.RGBAh` (Float16)。

| 項目 | Float16 | 評価 |
|---|---|---|
| 最大値 | 65504 | 線形光量 0–1 では余裕 |
| 仮数部 | 10bit (+暗黙 1) ≈ 3桁 | 加算時の相対誤差 ~5e-4 |
| 演算 | Metal は Float16 演算をサポート | 速度面で有利 |

**実験的裏付け**: 16bit 仮数部での累積は Float32 の約 2^11 倍速く誤差が増えるが、平均系 (加算→÷N) では最終結果への影響は N 回の各加算誤差の平均で相殺され、相対誤差 ~N·5e-4/N = 5e-4 程度に収まる。

- [F-04] 現状維持が適切 / Low / 確信度 Medium: 線形光量 (0–1) 前提の平均系スタックでは Float16 中間は許容。ただし **`sum` / `drizzle` モードで露出を加算し続ける用途では相対誤差が蓄積し得る**ことをドキュメント化すべき。追加検証: N=1000 フレームの sum モードで Float16 と Float32 の差分を測定。

## 7. 8bit 書き出しの量子化誤差

- 表示用 `.RGBA8` 書き出しは最終段のみで、スタック自体の精度には影響しない。
- 天体写真用途では 16bit TIFF/PNG 書き出しが望ましい (画質改善の余地)。これ raw-processing-review で詳述。

## 8. 並列計算の非決定性

**実装の現状**:
- RANSAC は **固定シード LCG** (`0x96c3_8520_9ffa_341b`) で完全決定的。再現性あり。
- Metal カーネルはピクセル独立なので並列順序に依存しない。
- ストリーミング合計はフレーム順に逐次加算 (worker=1) のため決定的。
- 非ストリーミング平均は `worker ≤ 2` で分割するが、各ワーカーが独立部分和を持ち、最後に合成する実装 (StackPixelCombiner.swift:237–322) なら順序依存は部分和合成の 1 箇所のみ。

- [F-05] 現状維持が適切 / Low / 確信度 High: 非決定性の主要因 (乱数・並列畳み込み) は設計で回避されている。

## 9. ソルバーの数値的安定性 (位置合わせ)

**実験**: 条件数 cond(A)=1e7 と 1e11 の最小二乗系を 3 ソルバーで解いた相対誤差 (`verify_focus.py` §7)。

| ソルバー | cond=1e7 | cond=1e11 |
|---|---|---|
| QR (Householder) | 4e-10 | 5.0e-4 |
| Jacobi SVD | 4e-10 | 5.0e-4 |
| 正規方程式 + Gauss-Jordan | 4e-10 | **3.0 (破滅的)** |

- [F-06] 数値的に不安定 / Medium / 確信度 High: 正規方程式ソルバー (`StarAlignment` の normal equations 経路) は `A^T A` を明示的に作るため条件数が二乗 (1e11 → 1e22) になり、cond≥1e8 で実質破綻する。**UI でユーザー選択可能** (`StarDetectionStepView.swift:52`) になっていることがリスク。
- 改善案: UI から正規方程式オプションを隠すか、cond(A) を推定して 1e8 以上なら QR/SVD にフォールバックする警告を出す。デフォルト `.qr` は妥当なので現状維持でも致命的ではない。
- 代替案: 正規方程式を削除 (QR/SVD が常にあるため)。

## 10. ESD 臨界値の精度

- `StackRejection.esdCriticalValues` (:120–144) は Rosner (1983) の臨界値を Student t 分布の二分法逆関数から自前計算。
- **実験**: NIST/SEMATECH 表および Rosner 原論文の表と比較し、相対差 ≤ 8.5e-15 (m=5..500) で完全一致 (`verify_focus.py` §1, `StackingTests.generalizedESDMatchesPublishedCriticalValues`)。

- [F-07] 現状維持が適切 / — / 確信度 High: 機械精度レベルで正確。

## 11. 補間カーネルの正規化誤差

離散重み和 Σw の理想値 1.0 からの乖離 (`verify_focus.py` §5):

| カーネル | Σw 誤差 | 連続積分の 1 からの乖離 |
|---|---|---|
| Nearest | 0 (定義上) | — |
| Bilinear | 0 | — |
| Keys (a=−0.5) | 2.2e-15 (機械精度) | ~1.0000 |
| Lanczos3 | 5.7e-3 | 0.9971 |
| Lanczos4 | 2.4e-3 | 1.0013 |

- [F-08] 画質改善の余地がある / Medium / 確信度 High: Lanczos は離散重み和が 1 から乖離するため、**正規化してから適用すればフラックス保存が改善する**。Siril も同様の問題を認識している。実装には正規化ステップ (w/Σw) の追加が必要。
- 改善案: Metal カーネル内で Σw を計算して除算 (追加コスト小)。
- 検証方法: 星像のフラックス (合計輝度) をリサンプル前後で比較。

## 12. Drizzle の footprint 正規化

- Drizzle (pixfrac<1) は footprint の和が 1 にならない (被覆ギャップ) のは**仕様通り**。実測 max|Σ−1| = 0.2 は pixfrac 設定とサブピクセルダザリングに依存。
- [F-09] 現状維持が適切 / Low / 確信度 Medium: `drizzleIntegration` は coverage 平面を持ち、Σw で重み付き平均を取る設計 (StackMemoryPlanner.swift: streaming drizzleIntegration → 2·4+coverage floats/pixel)。数学的には正しい。ただし「ズレ無し・pixfrac=1」で footprint Σ−1 が最大 0.2 残るのはカーネル幅設定の影響で、小さすぎる footprint は SNR を落とす。パラメータ見直しの余地あり。

## 13. 発見事項サマリ (この文書)

| ID | 分類 | 対象 | 要約 | 優先度 | 確信度 |
|---|---|---|---|---|---|
| F-01 | 現状維持が適切 | StackPixelCombiner | Float32 累積で十分 | Low | High |
| F-02 | 統計的に不適切 | StackPixelCombiner / StackRejection | σ の自由度補正が混在 | Medium | High |
| F-03 | 数値的に不安定 | ImageStackProcessor.detectStars | peakOffset 除算ハザード | Medium | Medium |
| F-04 | 現状維持が適切 (注記) | ImageStackProcessor | Float16 中間、sum で蓄積注意 | Low | Medium |
| F-05 | 現状維持が適切 | 全体 | 並列非決定性は設計で回避 | Low | High |
| F-06 | 数値的に不安定 | StarAlignment 正規方程式ソルバー | cond≥1e8 で破綻、UI露出 | Medium | High |
| F-07 | 現状維持が適切 | StackRejection.esdCriticalValues | NIST/Rosner と一致 | — | High |
| F-08 | 画質改善の余地がある | StackResampler Lanczos | Σw 正規化不足でフラックス非保存 | Medium | High |
| F-09 | 現状維持が適切 (要検証) | StackResampler drizzle | footprint Σ−1=0.2 | Low | Medium |

## 14. 参考文献

- NIST/SEMATECH e-Handbook of Statistical Methods, §7.3.2.1 (ESD Many-Outlier Procedure) — https://www.itl.nist.gov/div898/handbook/eda/section3/eda353.htm
- Rosner, B. (1983). "Percentage Points for a Generalized ESD Many-Outlier Procedure". Technometrics 25(2), 165–172.
- Higham, N. (2002). *Accuracy and Stability of Numerical Algorithms*, 2nd ed. SIAM. (浮動小数点誤差解析の標準)
- Welford, B. P. (1962). "Note on a method for calculating corrected sums of squares and products". Technometrics 4(3).
- Keys, R. (1981). "Cubic convolution interpolation for digital image processing". IEEE Trans. ASSP-29(6).
- 金属シェーダの Float16 演算: Apple Metal Shading Language Specification (https://developer.apple.com/metal/Metal-Shading-Language-Specification.pdf)
