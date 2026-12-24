# 改善ロードマップ (improvement-roadmap.md)

> Astrux Scientific & Numerical Algorithm Audit — 監査フェーズの成果物。
> 監査で発見した全問題を a.md §9 の優先順位に従って統合し、実装推奨順序・リスクを示す。
> **本ドキュメントは計画のみであり、本番コードは変更していない。**

## 1. 全発見事項の統合表

出典: F = numerical-analysis.md, S = stack-algorithm-review.md, R = image-registration-review.md, RAW = raw-processing-review.md。

### 1.1 数学的に誤っている

| ID | 対象 | 問題 | 優先度 | 確信度 |
| --- | --- | --- | --- | --- |
| S-09 | `percentileMean` (StackRejection.swift:5–12) | クリップ窓 `[c−0.2|c|, c+0.1|c|]` が中央値 c に比例 → c→0 で窓が消失 (kept 81.9%→0.3%), 相対バイアス −0.064, 非対称 (負方向だけ広い) という数学的誤り | **High** | High |

### 1.2 数値的に不安定

| ID | 対象 | 問題 | 優先度 | 確信度 |
| --- | --- | --- | --- | --- |
| F-03 / R-04 | `peakOffset` (ImageStackProcessor.swift:993) | 放物線分母 `2p−b−a` が 0 → NaN/巨大オフセットが座標へ伝播 | Medium | High |
| F-06 | ソルバ選択 (StarAlignment.swift:381–397) | 正規方程式が UI で選択可能。cond=1e11 で誤差 3.0 (破綻) | Medium | High |
| F-02 | σ 計算の一貫性 | `sigmaClipped` は母分散 ÷N, `StackRejection` は標本分散 ÷(n−1) が混在。小 N で棄却限界が ~8% 異なる | Medium | High |

### 1.3 画質を損なう問題

| ID | 対象 | 問題 | 優先度 | 確信度 |
| --- | --- | --- | --- | --- |
| R-11 | ChromaticRegistration | 色ずれ補正が整数ピクセルのみ → ±0.5 px 残差 = 色フリンジ | **High** | High (仕様) / Medium (改善幅) |
| F-08 | Lanczos リサンプリング | 離畳み重み和 Σw ≠ 1 (3: 0.997, 4: 1.001) → フラックス −0.3% | Medium | High |
| F-09 / R-09 | drizzle footprint | 重み和乖離 20% → エッジ フラックス誤差 | Medium | High |
| RAW-01 | macOS RAW デコード | options nil — 線形性が未保証 | **High** | High/Medium |
| RAW-02 | iOS CIRAWFilter | プロパティ未設定 — ブース/トーンが既定適用 | **High** | High/Medium |
| R-01 | detectStars | 検出が 8-bit sRGB 量子化後に行われる | Medium | Medium |
| RAW-05 | エクスポート | 8-bit 出力でスタックの √N 恩恵が失われる余地 | Medium | High/Medium |

### 1.4 統計的に不適切

| ID | 対象 | 問題 | 優先度 | 確信度 |
| --- | --- | --- | --- | --- |
| S-07 | Sigma Clipping | 小 N 盲点: z_max = n/√(n−1) → N≤7 で 1 外れ値を原理的に棄却不能 | **High** | High |
| S-08 | Kappa-Sigma | 小 N 盲点: z_max = √(n−1) → N≤9 で棄却不能 | **High** | High |
| S-11 | Median Sigma Clip | 中心代入で外れ値が 1/N の重みで残存 + N≤9 盲点 (N=9 で RMSE 93.8, X=1000) | **High** | High |
| S-02 | Weighted Mean | 重みが未定義/一様 — 逆分散重み付け (SNR²) で理論最適にできる | Medium | High (理論) / Medium (実装影響) |
| R-02 | detectStars 閾値 | mean+2.2σ が星自身で押し上げられ、星密度が高いと検出漏れ | Medium | Medium |

### 1.5 アルゴリズムの改善余地

| ID | 対象 | 問題 | 優先度 | 確信度 |
| --- | --- | --- | --- | --- |
| S-13 | Winsorized Mean | 1.134 係数の理論校正は正しい (実測 1.1334)。小 N で最良の棄却特性 — 既定アルゴリズムへの採用推奨 | Medium | High |
| R-06 | 三角形ハッシュ | 相似不変のみ — 強歪曲レンズで失敗余地 | Low | Medium |
| R-10 | 動的歪曲係数 | 単一係数モデルの表現力限界 (ゲートで安全) | Low | Medium |
| RAW-06 | CFA 直接処理 | デモザイクを OS デコーダに委譲 (上級機能として将来検討) | Low | High |
| RAW-07 | チャンネル別ノイズ | クリッピングがチャンネル相関を考慮しない | Low | Medium |

### 1.6 計算速度・メモリ効率

| ID | 対象 | 問題 | 優先度 | 確信度 |
| --- | --- | --- | --- | --- |
| F-01 | Float32 累積 | 大 N での rel 誤差 ≤ 2.62e-7 — 実害なし (Double 累算済みの箇所あり) | Low | High |
| F-04 / RAW-04 | Float16 中間 | 高輝度側の相対量子化 ~1e-4 — 影響は追試必要 | Low | Medium |
| F-05 | 並列決定論 | 検証済み — 問題なし | — | High |
| (計測) | 性能 | アルゴリズム切替の実行時間差の定量計測が未実施 (benchmark-plan.md フェーズ C) | Low | — |

### 1.7 テスト不足

| ID | 対象 | 問題 | 優先度 | 確信度 |
| --- | --- | --- | --- | --- |
| T-01 | StarDetectorTests | 6 tests のみ — 検出・重心・登録の統計的性質が未テスト | Medium | High |
| T-02 | 小 N 盲点回帰 | sigmaClip/kappa/medianSigma の N=3–11 棄却率テストなし | **High** | High |
| T-03 | percentileClipMean ゼロ中央値 | c≈0 で窓崩壊する回帰テストなし (S-09 と対) | **High** | High |
| T-04 | peakOffset プラトー | 分母 0 の単体テストなし (F-03 と対) | Medium | High |
| T-05 | RAW 線形性 | RAW デコードの線形性テストが環境変数依存 (RAW-08) | Medium | High |
| T-06 | 端到端合成スタック | D1–D10 データセットでの RMSE/FWHM/flux スイートなし (benchmark-plan.md §5.2) | Medium | High |

### 1.8 現状維持が適切 (変更不要と判断)

S-01 (mean/median/max/min/sum の基本統計), S-03 (median), S-04 (max/min), S-05 (sum),
S-06 (percentile, type-7 正しい), S-10 (MAD clip, 1.4826 標準), S-12 (winsorized 反復収束),
S-14 (linear fit, L1 ロバスト, 共分散正しい), S-15 (GESD, Rosner 完全一致),
R-03 (LoG 異方性 — 影響小), R-05 (重心 — 優秀), R-07 (RANSAC — 決定論的で妥当),
R-08 (projective — エスカレーション+CV で妥当), RAW-03 (線形ワークスペース), RAW-06 (CFA 委譲)。

## 2. 実装推奨順序 (実装フェーズで実施)

a.md §9 の優先順位 (1. 数学 → 2. 数値 → 3. 画質 → 4. 統計 → 5. アルゴリズム → 6. 速度 → 7. テスト) に基づく。

### フェーズ 1: 数学的誤りの修正 (最優先)

1. **S-09: percentileClipMean の窓スケール修正** (High/数学的誤り)
   - 現状: 窓を中央値 |c| に比例 → 修正: 尺度推定 (MAD または winsorizedScale) に比例。
     例: `[c − k·σ̂, c + k·σ̂]`, σ̂ = 1.4826·MAD。
   - 検証: D2 (巨大外れ値) で kept 率とバイアス。c→0 でも窓が開くことを回帰テスト (T-03)。
   - リスク: 低。アルゴリズム 1 つで、既存テスト (StackingTests) に回帰を追加すれば安全。

### フェーズ 2: 統計的正しさ (小 N 対策)

2. **T-02 → S-07/S-08/S-11: 小 N 盲点の対処** (High/統計)
   - 対処案: (a) N<10 で winsorizedMean への自動フォールバック、または
     (b) UI で小 N 警告、または (c) MAD ベースの棄却限界に変更。
   - 推奨: (a) の自動フォールバック (ユーザーが意識不要, winsorized の小 N 特性は実測で最良)。
   - 検証: D1/D2 データセットで N=3–25 の RMSE 比較 (監査ハーネスを回帰テスト化)。
   - リスク: 中。既定動作が変わるためリリースノートが必要。フォールバックは挙動変化を
     明示する UI 設計が望ましい。

### フェーズ 3: 画質改善 (色ずれ → フラックス)

3. **R-11: 色ずれのサブピクセル化** (High/画質)
   - 現状: 整数ピクセル探索 → 改善: R/G/B 各チャンネルで `StarCentroid` を計算し、
     重心差の中央値でサブピクセル補正。実装は ChromaticRegistration 内で完結。
   - 検証: D8 (色ずれ 0.3–1.5 px) で残差測定。目標: ±0.5 px → ≤0.05 px。
   - リスク: 低〜中。計算コストは星数比例 (重心計算はバッチ化済み)。

4. **F-08: Lanczos Σw 正規化** (Medium/画質)
   - Metal kernel でサンプル重みの和で割る (1 行相当)。
   - 検証: D6 (サブピクセル移動) で flux error。目標: ≤0.5% → ≤0.05%。
   - リスク: 低。数学的に厳密。性能影響はわずか (除算 1 回/ピクセル)。

5. **F-09/R-09: drizzle footprint 正規化** (Medium/画質)
   - footprint を正確に丸め交差で計算し Σ=1 に正規化。
   - 検証: drizzle 単体テスト + D6 で flux error。
   - リスク: 中。drizzle 実装の理解が必要。

### フェーズ 4: 数値的安定性

6. **F-03/R-04: peakOffset 分母ガード** (Medium/数値)
   - `guard abs(denom) > 1e-6·peak else { return 0 }` 相当。1 行修正。
   - 検証: プラトー合成データの単体テスト (T-04)。
   - リスク: 極小。

7. **F-06: 正規方程式ソルバの UI ガード** (Medium/数値)
   - UI 選択肢から削除するか、cond 推定値 > 1e8 で QR へ自動フォールバック + 警告。
   - 検証: cond 掃引テスト (監査ハーネスを回帰化)。
   - リスク: 低。既定は QR のまま。

8. **F-02: σ の自由度統一** (Medium/数値)
   - `sigmaClipped` を標本分散 ÷(n−1) に統一 (小 N での棄却限界整合)。
   - 検証: N=5–11 の棄却率が StackRejection 系と一致すること。
   - リスク: 低〜中。棄却挙動がわずかに変化。

### フェーズ 5: RAW 線形性

9. **RAW-01/RAW-02: デコードの線形性制御** (High/画質)
   - macOS: デコードオプション明示 + 線形性実機検証。
   - iOS: CIRAWFilter の boost/トーンを明示無効化。
   - 検証: 段階露出 RAW 系列 (D11) の線形回帰。実機での機種別確認が必要。
   - リスク: 中〜高。デコーダ挙動は OS バージョン依存で、既存ユーザーの見た目が変わる可能性。
     段階的ロールアウト (設定オプション → 既定変更) を推奨。

### フェーズ 6: 統計改善

10. **S-02: Weighted Mean の逆分散重み付け** (Medium/統計)
    - 重み = 1/σ̂² フレーム分散 (背景 RMS から推定), 正規化 Σw=1, ゼロ重みガード。
    - 検証: D5 (背景ドリフト) で SNR 改善定量。
    - リスク: 低。新規オプションとして追加し既定は現状維持でもよい。

11. **R-02: 検出閾値の MAD 化** (Medium/統計)
    - mean+2.2σ → 中央値 + k·MAD (StarCentroid と一貫)。
    - 検証: 星密度を掃引した合成星野で検出数比較。
    - リスク: 低〜中。検出数が変わるため E2E の回帰確認が必要。

### フェーズ 7: テスト拡充

12. **T-01〜T-06**: 上記各修正の回帰テスト + StarDetectorTests 拡充 + 端到端合成スタック
    (benchmark-plan.md D1–D10)。

## 3. トレードオフの明示

| 変更 | 得るもの | 失うもの/注意 |
| --- | --- | --- |
| 小 N フォールバック (S-07/08/11) | 小 N での RMSE 大幅改善 | アルゴリズム選択のユーザー意図との乖離 (UI で明示必要) |
| Lanczos Σw 正規化 (F-08) | フラックス保存 | 1 除算/px の性能影響 (微小) |
| 色ずれサブピクセル (R-11) | 色フリンジ解消 | 星数に比例する計算コスト増 (重心計算は既にバッチ化済みで小) |
| RAW 線形化制御 (RAW-01/02) | 統計処理の前提が成立 | OS デコーダの見た目が変わり、既存ユーザーの画質印象が変わる可能性 |
| Float32 全面化 (F-04/RAW-04) | 累積誤差低減 | メモリ 2 倍。効果は未実測のため先に計測 (追加検証が必要) |
| 検出閾値 MAD 化 (R-02) | 星密集での検出改善 | 検出数変化 → 登録・スタック全体の回帰確認が必要 |

## 4. 追加検証が必要な項目

以下は本監査では確信度を断定できず、実装前に追加検証を推奨する。

| 項目 | 必要な検証 |
| --- | --- |
| F-03 (peakOffset) | 実画像で分母ゼロ/微小の発生頻度 (プラトーは稀と推定) |
| F-04/RAW-04 (Float16) | 200 フレーム合成スタックでの Float16 vs Float32 RMSE 実測 |
| F-09 (drizzle) | 実际の dither 分布での footprint 乖離の分布 |
| R-01 (8-bit 検出) | 弱星検出率への正味影響 (sRGB が暗部感度を上げる効果との相殺) |
| R-06 (三角形ハッシュ) | 歪曲の強いレンズでの対応付け失敗率 |
| R-10 (歪曲係数) | 複合歪曲データでの残差 |
| RAW-01/02 (線形性) | 実機・複数機種での段階露出検証 |
| S-02 (逆分散重み) | 背景推定誤差が重みに与える影響 (誤重みが逆効果になる条件) |

## 5. 参考文献総覧

- Rosner, B. (1983). *Percentage Points for a Generalized ESD Many-Outlier Procedure*. Technometrics 25(2), 165–172.
- NIST/SEMATECH e-Handbook of Statistical Methods, §7.1.2.7 (ESD).
- Hyndman, R. J., Fan, Y. (1996). *Sample Quantiles in Statistical Packages*. American Statistician 50(4). — type-7 percentile の根拠。
- Higham, N. J. (2002). *Accuracy and Stability of Numerical Algorithms*, 2nd ed. — 浮動小数点累積, 正規方程式条件数二乗, QR/SVD。
- Keys, R. G. (1981). *Cubic Convolution Interpolation for Digital Image Processing*. IEEE TASSP 29(6).
- Fischler, M. A., Bolles, R. C. (1981). *Random Sample Consensus*. Comm. ACM 24(6).
- Brown, M., Lowe, D. G. (2007). *Automatic Panoramic Image Stitching using Invariant Features*. IJCV.
- Hartley, R., Zisserman, A. (2004). *Multiple View Geometry*, 2nd ed.
- Malvar, H. S., He, L., Cutler, R. (2004). *High-Quality Linear Interpolation for Demosaicing of Bayer-Patterned Color Images*. ICASSP.
- Duda, R. O., Hart, P. E. (1972). *Use of the Hough Transformation*. Comm. ACM 15(1).
- Apple Developer Documentation: ImageIO, CIRAWFilter, Metal Performance Shaders.
- Siril 1.4.4 公式ドキュメント (registration, stacking, RAW preprocessing)。
- Astropy / Photutils / ccdproc 公式ドキュメント。
- Sirius KWJ — Sequator は公式なアルゴリズム文書が存在しないため比較対象から除外 (推測で断定しない)。
