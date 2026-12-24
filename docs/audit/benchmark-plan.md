# ベンチマーク・検証計画 (benchmark-plan.md)

> Astrux Scientific & Numerical Algorithm Audit — 監査フェーズの成果物。
> a.md §6 に基づき、合成データによる科学的検証の実行計画を定める。
> 監査フェーズで既に実行した検証の結果と、今後追加すべき検証を区別して記載する。
> 本番 Swift コード・既存テストは変更しない。Python は検証専用に使用する。

## 1. 検証環境と原則

- Swift が本番実装。Python (numpy/scipy) は**数学的参照実装・検算・可視化**に限定する。
- OpenCV は使用しない (a.md の制約)。
- 検証は「Swift 実装と同一の数学を Python で再実装し、理論値と比較する」方式。
  Swift 自体の呼び出しテストは既存 `AstruxTests` (StackingTests.swift 80 tests) が担う。
- 乱数はシード固定で再現可能にする。

## 2. 既に実行済みの検証 (監査フェーズ)

以下は Python 参照実装で実行済み。詳細数値は各監査ドキュメントを参照。

| 検証 | 結果 (要旨) | 参照 |
| --- | --- | --- |
| ESD 臨界値 | Rosner の理論値と相対差 ≤ 8.52e-15 (NIST 表と一致) | stack-algorithm-review.md §1.15 |
| percentileClipMean | 窓崩壊: kept 81.9%→0.3% (中央値→0), 相対バイアス −0.064 | stack-algorithm-review.md §1.10 |
| winsorizedScale 校正 | c=1.5 の理論係数 1.1334 (winsorized 分散比 0.7785) | stack-algorithm-review.md §1.13 |
| medianSigma 盲点 | N≤9 で巨大外れ値を棄却しない (N=9 で RMSE 93.8, X=1000) | stack-algorithm-review.md §1.12 |
| sigmaClip/kappa 盲点 | z_max = n/√(n−1), √(n−1) の理論導出と実測一致 | stack-algorithm-review.md §4 |
| カーネル周波数応答 | Lanczos3 H(0.25)=0.9979, H(0.75)=0.0093; Σw 誤差 5.7e-3 | image-registration-review.md §5.2 |
| drizzle footprint | max|Σ−1| = 0.2 | image-registration-review.md §5.3 |
| ソルバ条件数 | cond=1e11: QR 2.6e-7, SVD 5.0e-4, 正規方程式 3.0 | image-registration-review.md §4.2 |
| 重心精度 | 放物線 +0.0004 px σ0.024; 閾値重心 −0.0042 px | image-registration-review.md §2.2 |
| Float32 累積 | 0.05 DN 平均, N=50 で rel 2.62e-7 | numerical-analysis.md F-01 |

## 3. 合成画像データセット (a.md §6 完全対応)

### 3.1 基本シーン

```python
scene = sky_background + sum_of_gaussian_stars + noise_terms
```

- 背景輝度: B = 100 DN (16-bit スケール) を基準、変数化。
- 星: 2D ガウシアン `A·exp(−r²/2σ²)`, FWHM 2–6 px, 位置・フラックス既知。
- 合成は Float64 で行い、最終的に Swift ワークスペース相当 (Float16 相当の丸め) に落とす。

### 3.2 ノイズ・外れ値モデル

| モデル | 数式 | 用途 |
| --- | --- | --- |
| Gaussian read noise | `N(0, σ_read²)` | 基本ノイズ (σ_read = 5 DN) |
| Poisson (shot) noise | `Poisson(S)` — 各画素の光子数 | 物理的に正しい信号依存ノイズ |
| Hot pixels | 一定高輝度 (確率 1e-4/画素) | クリッピング必須の外れ値 |
| Dead pixels | 一定 0 | Min 系の検証 |
| Cosmic ray 相当 | 1–5 px の鋭い高輝度線分, 確率 2e-5/画素 | 外れ値棄却の主ターゲット |
| 流星 | 長い線分 (数百 px), 1 フレームのみ | Median/Winsorized の優位性検証 |
| 衛星トレイル | 直線軌跡 + 移動, 複数フレーム | 時間相関あり外れ値 |
| 背景輝度変動 | フレーム間で B ± 10% 線形ドリフト | Weighted Mean の重み検証 |
| 星位置ずれ | フレーム間で整変換 (0–30 px) + サブピクセル (0–1 px) | 位置合わせ→スタック結合 |
| 歪曲 | 放射歪曲 k·r³ (k = 0.001–0.01) | 登録・歪曲係数推定の検証 |
| 色チャンネル差 | R/G/B で σ_read を 0.8/1.0/1.3 倍, 色ずれ 0.3–1.5 px | 色ずれ補正・チャンネル統計 |
| 段階的露出 | 露出 2^k 倍系列 | RAW 線形性検証 (RAW-01) |

### 3.3 データセット行列

| データセット | N フレーム | ノイズ | 外れ値 | ずれ | 検証対象 |
| --- | --- | --- | --- | --- | --- |
| D1 小 N 純ノイズ | 3, 5, 7, 9, 11, 25 | read only | なし | 0 | 小 N でのクリッピング盲点 (S-07/08/11) |
| D2 巨大外れ値 | 5–25 | read | 1 フレームに +1000σ 点 | 0 | 全アルゴリズムの外れ値耐性 |
| D3 宇宙線 | 50 | read+shot | 宇宙線 2e-5 | 0 | クリッピング効率と正規星の保持 |
| D4 流星・衛星 | 50 | read+shot | 流星 1 本/衛星 3 フレーム | 0 | median 系の優位性 |
| D5 背景ドリフト | 25 | read+shot | なし | 0 | Weighted Mean 重み (S-02) |
| D6 サブピクセル移動 | 25 | read+shot | なし | 0–1 px 一様 | リサンプリング+スタック品質 (F-08) |
| D7 歪曲あり | 25 | read+shot | なし | 5–30 px + k 歪曲 | 登録全体 (R-06, R-10) |
| D8 色ずれ | 25 | チャンネル差 | なし | 0 + 色ずれ 0.3–1.5 px | ChromaticRegistration (R-11) |
| D9 大 N 純ノイズ | 200, 1000 | read+shot | なし | 0 | Float16/32 累積誤差 (F-01, F-04, RAW-04) |
| D10 熱/死に畫素 | 25 | read | hot 1e-4, dead 1e-4 | 0 | Max/Min の妥当性 |

## 4. 評価指標 (a.md §6)

| 指標 | 定義 | 主な検証対象 |
| --- | --- | --- |
| RMSE | `√(mean((x−x_true)²))` | 全体 |
| MAE | `mean(|x−x_true|)` | 外れ値耐性 (L1) |
| SNR | 星フラックス / (背景 RMS × √aperture 面積) | 星の検出性 |
| PSNR | `20·log10(peak/RMSE)` | 参考 (単独では使用しない) |
| SSIM | 構造類似度 | 参考 (単独では使用しない) |
| Background RMS | 星のない領域の σ | ノイズ低減の定量 |
| Star FWHM | 2 次ガウシアンフィット or 2 次モーメント | リサンプリングによる鮮鋭度劣化 |
| Star Centroid Error | `|centroid_stacked − centroid_true|` | 位置合わせ精度 |
| Star Flux Error | `|flux_stacked − flux_true| / flux_true` | フラックス保存 (F-08, F-09) |
| Artifact Residual | `|stack − median_reference|` の局所最大 | クリッピング痕跡・流星残渣 |
| Memory Usage | ピーク実メモリ (Swift: task_vm_info; Python: resource) | 性能 |
| Execution Time | ウォールクロック, 3 回中央値 | 性能 |

PSNR/SSIM は参考値に留め、星の形状 (FWHM)・フラックス・背景ノイズ・色正確度を
必ず併記する (a.md §6 の要求)。

## 5. 実行計画

### 5.1 フェーズ A: 既存ハーネスの整理 (即時可能)

- 監査で作成した検証スクリプトを `Tools/audit/` (または docs/audit/scripts/) に整理:
  - ESD 臨界値検証
  - percentileClipMean / medianSigma / sigmaClip / kappa / winsorized の小 N 盲点
  - カーネル周波数応答 (DFT)
  - ソルバ条件数掃引
  - 重心モンテカルロ
- 各スクリプトに `--seed`, `--out` を付与し、結果を JSON/CSV で吐く。

### 5.2 フェーズ B: 端到端合成スタック (Swift 側)

- D1–D10 を FITS/TIFF で書き出し、Astrux のインポート→登録→スタック→エクスポートを
  実行 (UI またはテスト経由)。
- 正解画像との RMSE/FWHM/flux/centroid を自動計算。
- これは「Swift 本番コードの変更」ではなくテストデータ準備であり、制約に反しない。

### 5.3 フェーズ C: 性能計測

- 24 MP × N フレームのスタッキング時間 (アルゴリズム別) とピークメモリ。
- Metal (リサンプリング) と CPU (統計) のボトルネック分離。
- GPU 最適化評価の際は Optimize for GPU スキルの指標 (occupancy, memory bandwidth) を参照。

### 5.4 合否基準の例

| 検証 | 合格基準 |
| --- | --- |
| 小 N 盲点 | N≥9 で 100σ 外れ値棄却率 100% (現状 medianSigma は不合格 → S-11) |
| クリッピング効率 | D3 で宇宙線除去率 ≥ 99%, 正規星画素の誤棄却 ≤ 0.5% |
| フラックス保存 | FWHM 2.83 px の星で flux error ≤ 0.5% (F-08 修正後の目標) |
| 重心 | centroid error ≤ 0.05 px (現状達成) |
| ノイズ低減 | 200 フレームで背景 RMS ≥ √200/√3 倍改善 (理論比) の 95% 以上 |

## 6. 既存テストとの関係 (テストカバレッジ)

- `AstruxTests/StackingTests.swift`: 80 tests — アルゴリズムの回帰確認は既にある。
- `AstruxTests/StarDetectorTests.swift`: **6 tests のみ** — 検出・重心・登録の統計的性質の
  テストが不足 (本監査の結論: テスト不足)。
- 監査で判明した「合成データでのみ発見できる」性質 (小 N 盲点, 窓崩壊, Σw 非正規化) は
  既存テストでは検出できない。`improvement-roadmap.md` に追加テストを一覧化した。

## 7. 参考文献

- NIST/SEMATECH e-Handbook of Statistical Methods — Generalized ESD の臨界値表。
- Rosner, B. (1983). *Percentage Points for a Generalized ESD Many-Outlier Procedure*. Technometrics 25(2).
- Astropy `ccdproc` ドキュメント — 合成 CCD データ生成 (`ccdproc.utils` / `photutils` の make_noise_image 等)。
- Photutils ドキュメント — aperture photometry と flux の定義。
- SciPy ドキュメント — `scipy.stats.poisson`, `skimage.metrics.structural_similarity` 相当の定義。
