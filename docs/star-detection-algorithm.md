# 星検出アルゴリズム詳細

## 1. 目的
- 星点の再現率と精度を両立し、アラインとユーザー選択の基礎データを作る
- ホットピクセル、地上光、線状ノイズを抑制する

対象実装:
- StarStacker/processing/star_detect.swift

フローチャート:
- algorithm-flowcharts.md の「2. 星検出（Native DoG）」

## 2. 検出系の構成
### 2.1 主系統: Native DoG（Step1/マスク生成）
- detectStarsDoG(...)
- NativeDoGStarDetector

### 2.2 補助系統: 軽量LoG近似（アライン用）
- detectStars(in:context:extent:)

## 3. 主系統（Native DoG）
### 3.1 前処理
入力強度画像を $I(x,y)$ とする。
- 長辺を1200pxへ縮小
- grayscale + contrast/gamma調整
- GrayImageへ変換（float luminance）

### 3.2 DoG応答

$$
D(x,y)=\max\left((G_{\sigma_s}*I)(x,y) - (G_{\sigma_l}*I)(x,y),\ 0\right)
$$

ここで $\sigma_s < \sigma_l$。

### 3.3 動的しきい値

$$
T = \mu_D + k\sigma_D
$$

初回で0件なら $k$ を段階緩和（比率 1.0, 0.82, 0.68）して再試行。

### 3.4 2値化と局所最大

$$
B(x,y)=\mathbf{1}[D(x,y)\ge T] \cdot \mathbf{1}[\neg \mathrm{HotPixel}(x,y)]
$$

局所最大マスク:

$$
L(x,y)=\mathbf{1}\left[D(x,y) > D(u,v),\ \forall (u,v)\in\mathcal{N}_8(x,y)\setminus(x,y)\right]
$$

### 3.5 連結成分と特徴量
連結成分 $C_m$ ごとに以下を計測。

面積:

$$
A_m = |C_m|
$$

周長近似 $P_m$ から円形度:

$$
\mathrm{Circ}_m = \frac{4\pi A_m}{P_m^2}
$$

DoG重み付き重心:

$$
\bar{x}_m = \frac{\sum_{(x,y)\in C_m} x\,D(x,y)}{\sum_{(x,y)\in C_m} D(x,y)},
\quad
\bar{y}_m = \frac{\sum_{(x,y)\in C_m} y\,D(x,y)}{\sum_{(x,y)\in C_m} D(x,y)}
$$

二次モーメント由来の $\sigma$ から FWHM:

$$
\mathrm{FWHM}_m = 2\sqrt{2\ln 2}\,\sigma_m \approx 2.3548\sigma_m
$$

ピーク比:

$$
R_m = \frac{\max_{(x,y)\in C_m} D(x,y)}{\frac{1}{A_m}\sum_{(x,y)\in C_m} D(x,y)}
$$

### 3.6 採択条件
- $A_{min} \le A_m \le A_{max}$
- $\mathrm{Circ}_m \ge C_{min}$
- $\mathrm{FWHM}_{min} \le \mathrm{FWHM}_m \le \mathrm{FWHM}_{max}$
- $R_m \ge R_{min}$
- 局所最大数 $\le L_{max}$
- 飽和画素なし
- 下部除外: $y/H \le 1-r_{bottom}$

### 3.7 感度連動
UI感度 $s\in[0.2,0.95]$ を使って
- $k$（thresholdSigma）
- $\sigma_s,\sigma_l$
- 形状/サイズフィルタ閾値

を連動調整する。

## 4. ホットピクセル除外
中心値 $c$、近傍平均 $\mu_n$、近傍最大 $m_n$ として、

$$
\mathrm{HotPixel} =
(c > T_{hot})
\land (m_n < 0.22c)
\land (c > 4\mu_n)
\land (c > 1.3T_{hot})
$$

を満たす点を除外する。

## 5. 補助系統（LoG近似）
アライン専用の高速抽出。

$$
L(x,y)=\max\left(4I(x,y)-I_N-I_S-I_E-I_W,\ 0\right)
$$

閾値:

$$
T_L = \mu_L + 2.2\sigma_L
$$

局所最大のみ採択し、brightness上位を対応点に使う。

## 6. UI選択ロジック
- 初期は全選択
- 点タップで有効/無効切替
- Undo/Redoは星配列スナップショットで管理
- 再検出もUndo対象

## 7. 不採用アルゴリズムと理由
1. 単純しきい値ピーク検出のみ
- 形状拘束が弱く誤検出が増える。

2. CIカーネルDoGのみ（成分計測なし）
- 円形度/FWHM/ピーク比の品質制御が難しい。

3. 全域無差別採択（下部除外なし）
- 地上光・テクスチャ誤検出が増える。

4. OpenCV依存
- iOS単体運用と依存管理の方針上、内製（Swift/Accelerate）を優先。

## 8. 既知の限界
- 地平線近傍の強い人工光で誤検出余地がある
- 密集星野で1成分内極大上限の影響を受ける
- PSF厳密フィットは未実装
