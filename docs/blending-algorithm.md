# 合成アルゴリズム詳細

## 1. 目的
空stack結果と地上stack結果を自然につなぎ、境界違和感と露出差を抑えながら星芯を保持する。

対象実装:
- StarStacker/ImageStackProcessor.swift
  - blendSkyAndGround
  - makeGroundMask
  - makeStarRegionMask

フローチャート:
- algorithm-flowcharts.md の「3. 合成（BlendPolicy）」

## 2. 記号
- $S(x)$: sky stack画像
- $G(x)$: ground stack画像
- $M_g(x)$: ground mask（white=ground）
- $M_s(x)=1-M_g(x)$: sky mask
- $M_\star(x)$: star region mask
- $I(x)$: 合成結果

基本合成式:

$$
I(x)=M(x)S(x)+(1-M(x))G(x)
$$

## 3. マスク生成
### 3.1 Ground mask
ブラシマスクを処理解像度へ再サンプルして $M_g$ を作る。

### 3.2 Sky mask

$$
M_s = 1 - M_g
$$

### 3.3 Star mask
基準画像でDoG検出した星近傍を円盤描画し、ガウシアンでソフト化:

$$
M_\star = \mathcal{G}_{\sigma_\star}(\mathrm{RasterizeStars})
$$

## 4. BlendPolicy
### 4.1 hardMask

$$
M = M_s
$$

鋭い境界。つなぎ目が出やすい。

### 4.2 alphaBlend

$$
M = \mathcal{G}_{\sigma_{\alpha}}(M_s)
$$

固定小半径ぼかしで自然化。

### 4.3 featherBlend
画像幅 $W$ とUIパラメータ $f$ から

$$
\sigma_f = \max(1, fW),
\qquad
M = \mathcal{G}_{\sigma_f}(M_s)
$$

遷移帯を可変にできる。

### 4.4 exposureMerge
まず地上露出を補正:

$$
\mathrm{EV} = -0.4 + 1.2c,
\qquad
G'(x)=2^{\mathrm{EV}}G(x)
$$

ここで $c\in[0,1]$ は exposureCompensation。次に feather相当マスクで

$$
I=M S + (1-M)G'
$$

### 4.5 luminanceGuidedBlend
skyから輝度誘導マスクを作成:

$$
L = \Gamma(\mathrm{Gray}(S),\ 0.72)
$$

星優先マスク:

$$
M_{prio} = \max\left(L,\ \mathcal{G}_{\sigma_\star}(M_\star)\right)
$$

空領域制約をかけるゲート:

$$
M = \min\left(\mathcal{G}_{\sigma_f}(M_s),\ M_{prio}\right)
$$

最終合成:

$$
I=M S + (1-M)G
$$

## 5. 合成後の安定化
合成の後段で実施:
1. 輝度アンカー

$$
I \leftarrow g_L I,
\quad
g_L=\mathrm{clamp}(L_{ref}/L_I,0.58,1.02)
$$

2. ピーク抑制

$$
I \leftarrow g_P I,
\quad
g_P=\mathrm{clamp}(0.86/P,0.18,1)
$$

3. 空限定ノイズ低減

$$
M_{dn}=\mathrm{soft}(M_s)(1-\mathrm{soft}(M_\star))
$$

$$
I_{dn}=M_{dn}\odot \mathrm{NR}(I) + (1-M_{dn})\odot I
$$

4. 星領域の軽い復元

$$
I_{out}=M_\star^{soft}\odot \mathrm{Sharpen}(I_{dn}) + (1-M_\star^{soft})\odot I_{dn}
$$

## 6. 設計上の意図
- マスク主導で空地の意味的分離を維持
- 露出補正を合成ポリシーに組み込み、地上暗部/明部の破綻を抑制
- 星保護マスクを複数段で使い、星芯の痩せと滲みを両方抑える

## 7. 不採用アルゴリズムと理由
1. 固定アルファ一発合成
- $M=\text{const}$ では地平線形状を反映できず不自然。

2. 強ぼかし一択
- 境界ディテールが失われ、前景が溶ける。

3. 露出補正なし合成
- 空地の輝度段差が残り、継ぎ目が目立つ。

4. 星保護なしdenoise
- 星像のFWHM増大（滲み）や芯欠けが出やすい。

## 8. 実運用の目安
- 境界段差が出る: alphaBlend / featherBlend
- 地上が暗い: exposureMerge + compensation上げ
- 星芯優先: luminanceGuidedBlend
- 風景輪郭優先: hardMask寄り
