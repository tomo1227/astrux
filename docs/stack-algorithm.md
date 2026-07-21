# Stackアルゴリズム詳細

## 1. 目的と前提
本アプリのstackは、複数フレームのランダムノイズを低減しつつ、星像の芯を保持し、露出暴れと誤アライン由来の破綻を抑えることを目的とする。

入力フレームを $F_i(x)$、理想信号を $S(x)$、ノイズを $N_i(x)$ とすると、

$$
F_i(x) = S(x) + N_i(x)
$$

平均化により、独立同分布ノイズ近似の下で

$$
\mathrm{Var}(\bar{N}) = \frac{\mathrm{Var}(N)}{N}, \quad \mathrm{SNR}\ \propto\ \sqrt{N}
$$

が期待できる。実運用では露出差・外れ値・誤アラインがあるため、単純平均ではなく多段安定化を採用している。

対象実装:
- StarStacker/processing/star_stack.swift
- StarStacker/Models.swift

フローチャート:
- algorithm-flowcharts.md の「1. Stackパイプライン」

## 2. 全体パイプライン
1. 幾何正規化（orientation補正 + extent統一）
2. 星ベース剛体アライン（回転 + 並進）
3. 空領域基準の露出正規化
4. StackMode別統合
5. denoise anchor混合
6. 輝度アンカーとピーク抑制
7. 空領域限定ノイズ低減 + 星領域復元

## 3. アライン
### 3.1 変換モデル
移動画像上の点 $p=(x,y)^\top$ と基準点 $q$ に対して

$$
\hat{q} = R(\theta)p + t, \quad
R(\theta)=
\begin{bmatrix}
\cos\theta & -\sin\theta\\
\sin\theta & \cos\theta
\end{bmatrix},\quad
t=(d_x,d_y)^\top
$$

を用いる（剛体変換）。

### 3.2 候補探索と評価
- 上位80星を使用
- ランダム2点対応を多数試行（RANSACライク）
- 各候補に対して最近傍誤差 $d_j$ を計算
- inlier条件: $d_j^2 \le \tau^2$（実装では $\tau^2=16$）

評価量:

$$
r = \frac{\#\mathrm{inliers}}{M},
\qquad
\mathrm{RMSE}=\sqrt{\frac{1}{K}\sum_{j\in\mathrm{inlier}} d_j^2}
$$

受理閾値:
- 厳格採用: $r \ge 0.22$ かつ RMSE $\le 2.4$
- 予備採用: $r \ge 0.15$ かつ RMSE $\le 3.1$

厳格採用だけで枚数が不足する場合は予備候補を品質順で補完し、S/N低下を抑える。

### 3.3 微調整
受理後、inlier残差平均で並進を補正:

$$
\Delta t = \frac{1}{K}\sum_{j\in\mathrm{inlier}} (q_j - \hat{q}_j),
\qquad t \leftarrow t + \Delta t
$$

## 4. 露出安定化
### 4.1 フレーム露出正規化
空マスク領域 $\Omega_{sky}$ の平均輝度を

$$
s_i = \frac{1}{|\Omega_{sky}|}\sum_{x\in\Omega_{sky}} I_i(x)
$$

とし、基準フレーム $s_{ref}$ に合わせて

$$
g_i = \mathrm{clamp}\left(\frac{s_{ref}}{s_i},\ 0.68,\ 1.28\right),
\qquad I_i^{norm}(x)=g_i I_i(x)
$$

を適用する。

### 4.2 出力輝度アンカー
最終合成画像 $I$ と基準画像の平均輝度を $L(I),L(ref)$ として

$$
g_L=\mathrm{clamp}\left(\frac{L(ref)}{L(I)},\ 0.58,\ 1.02\right),
\qquad I \leftarrow g_L I
$$

### 4.3 ピーク抑制
ピーク値 $P=\max_{x,c} I_c(x)$ が 0.90 を超える場合

$$
g_P = \mathrm{clamp}\left(\frac{0.86}{P},\ 0.18,\ 1.0\right),
\qquad I \leftarrow g_P I
$$

## 5. StackModeごとの統合
### 5.1 mean
輝度スコア上下をトリム後に平均:

$$
I_{mean}(x)=\frac{1}{|\mathcal{K}|}\sum_{i\in\mathcal{K}} I_i^{norm}(x)
$$

### 5.2 median（近似）
画素単位medianではなく、フレーム輝度順位の中央帯 $\mathcal{K}_{mid}$ を抽出して平均。高速化とロバスト性の折衷。

### 5.3 max

$$
I_{max}(x)=\max_i I_i^{norm}(x)
$$

### 5.4 percentile（実装近似）
トリムmeanを基底、maxをアクセントとして混合:

$$
I_p=(1-\alpha)I_{mean}+\alpha I_{max},
\qquad
\alpha=\min\left(\frac{p-0.5}{0.48},\ 0.35\right)
$$

### 5.5 sigmaClipMean
フレームスコア $s_i$ に対し

$$
|s_i-\mu_s| \le k\sigma_s
$$

を満たすフレームのみ平均。

### 5.6 weightedMean
重みを

$$
w_i \propto
\frac{1}{1+\beta\,|s_i-s_{med}|/\max(s_{med},\epsilon)}
\cdot
\left(1+\gamma\,b_i\right)
$$

で定義（$b_i$ はstar mask輝度指標、上限あり）し、

$$
I_w(x)=\frac{\sum_i w_i I_i^{norm}(x)}{\sum_i w_i}
$$

を用いる。

## 6. Denoise Anchor混合
上下トリム集合 $\mathcal{A}$ からanchor画像を作成:

$$
A(x)=\frac{1}{|\mathcal{A}|}\sum_{i\in\mathcal{A}} I_i^{norm}(x)
$$

stack結果 $I_{stk}$ と混合:

$$
I_{stab}=(1-\lambda)I_{stk}+\lambda A
$$

ここで

$$
\lambda = \lambda_{mode}\,(1-0.45 t_N),
\qquad t_N=\mathrm{clip}\left(\frac{N-2}{10},0,1\right)
$$

少枚数ほどanchor寄りにして安定化する。

## 7. 空限定ノイズ低減
2パス denoise:

$$
I_1 = \mathrm{NR}(I_{stab}; n_1,s_1),
\qquad
I_2 = \mathrm{NR}(I_1; n_2,s_2)
$$

適用マスク:

$$
M = \mathrm{soft}(M_{sky})\cdot\left(1-\mathrm{soft}(M_{star})\right)
$$

合成:

$$
I_{dn}=M\odot I_2 + (1-M)\odot I_{stab}
$$

星領域復元:

$$
I_{sh}=\mathrm{Sharpen}(I_{dn};\kappa(N)),
\quad
I_{out}=M_{star}^{soft}\odot I_{sh} + (1-M_{star}^{soft})\odot I_{dn}
$$

## 8. 不採用アルゴリズムと理由
1. 厳格アラインのみ（予備補完なし）
- 枚数不足で $\sqrt{N}$ 利得が失われ、ノイズ改善が体感しにくい。

2. max主体の既定運用
- $I_{max}$ はハイライトと背景ノイズを増幅しやすく、白飛びリスクが高い。

3. 露出正規化なし
- $g_i=1$ 固定では露出揺れがそのまま混入し、平均化後も明るさが不安定。

4. 全域ノイズ低減
- $M=1$ の運用では星芯と地上エッジまで平滑化し、解像感が低下。

## 9. 主要パラメータ（現行）
- align strict: inlierRatio 0.22 / RMSE 2.4
- align backup: inlierRatio 0.15 / RMSE 3.1
- exposure normalize gain: 0.68...1.28
- luminance anchor gain: 0.58...1.02
- peak limit trigger: 0.90
- peak target: 0.86
- denoise: 2-pass + frameCount適応
