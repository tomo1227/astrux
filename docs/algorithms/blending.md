# 合成アルゴリズム詳細

空のスタック結果と地上のスタック結果を自然につなぎ、境界の違和感と露出差を抑えながら星芯を保持する。5 つの BlendPolicy はどれも同じマスク合成の式を出発点にし、マスク $M$ の作り方と、合成前の地上露出補正の有無だけが違う。

対象実装:
- [ImageStackProcessor.swift](../../Astrux/ImageStackProcessor.swift#L1078)
  - [blendSkyAndGround](../../Astrux/ImageStackProcessor.swift#L1078)
  - [horizonBlend](../../Astrux/ImageStackProcessor.swift#L242)
  - [adjustGroundExposure](../../Astrux/ImageStackProcessor.swift#L1129)
  - [softenedMask](../../Astrux/ImageStackProcessor.swift#L1136)
  - [makeGroundMask](../../Astrux/ImageStackProcessor.swift#L1241)
- [Models.swift](../../Astrux/Models.swift#L160) の BlendPolicy(L160-193)

フローチャート:
- [../algorithm-flowcharts.md](../algorithm-flowcharts.md) の「3. 合成(BlendPolicy)」

## 1. 記号と基本式

- $S(x)$: sky stack 画像
- $G(x)$: ground stack 画像
- $M_g(x)$: ground mask(白=地面)
- $M_s(x)=1-M_g(x)$: sky mask
- $I(x)$: 合成結果
- $\mathcal{G}_\sigma$: 半径 $\sigma$ のガウシアンぼかし

基本合成式は次のとおり。

$$
I(x)=M(x)\,S(x)+(1-M(x))\,G(x)
$$

5 ポリシーすべてがこの式を使う。違いは $M$ をどう作るか、そして $G$ を合成前に補正するかだけだ。

## 2. マスク生成

### 2.1 ground mask

[makeGroundMask](../../Astrux/ImageStackProcessor.swift#L1241) が、手動ブラシ+ML 検出で作ったマスク(§3 は [other-algorithms.md](./other-algorithms.md))を処理解像度へスケール+平行移動+クロップして $M_g$ を作る(実装は L1241-1279)。DeviceGray 8bit・補間なしで読み、この段階ではぼかしを入れない。

### 2.2 sky mask

$$
M_s = \mathrm{invert}(M_g)
$$

[invertMask](../../Astrux/ImageStackProcessor.swift#L1143) は colorInvert フィルタで反転する(実装は L1143-1147)。buildStackedImage でも [invertMask](../../Astrux/ImageStackProcessor.swift#L1143) を介して sourceSkyMask と skyMask を作る(L113、L115)。

### 2.3 ぼかし半径の決定

マスクをぼかす半径は [horizonBlend](../../Astrux/ImageStackProcessor.swift#L242) がポリシーごとに決める(実装は L242-260)。基準になるのは [featherPixels](../../Astrux/ImageStackProcessor.swift#L242) だ(L246):

$$
f_{px} = \max\left(1,\ W\cdot\max\left(0.0001,\ \min(r,\ 0.08)\right)\right)
$$

$W$ は画像幅、$r$ は UI の featherRadius(0.004...0.05、既定 0.018)。画像幅の最大 8% が上限だ。$\alpha$ ブレンド用の固定ぼかしは 2.5×scale(L252-253)、noise モードは max(2.5×scale, $f_{px}$)(L248-249)で、scale は Drizzle 倍率に比例する([StarProtection.swift](../../Astrux/processing/StarProtection.swift#L27) L27-43)。

ポリシーごとのマスクの対応は次の表のとおり。

| BlendPolicy | マスク $M$ | 実装行 |
|---|---|---|
| hardMask | そのまま hardMask | L257-258 |
| alphaBlend | softenedMask(2.5×scale) | L259-260 |
| featherBlend | softenedMask($f_{px}$) | L261-262 |
| exposureMerge | softenedMask($f_{px}$) | L261-262 |
| luminanceGuidedBlend | softenedMask($f_{px}$) を輝度で補間(§3.5) | L263-264 |

[softenedMask](../../Astrux/ImageStackProcessor.swift#L1136) は clampedToExtent+gaussianBlur(radius max(r, 0.001))+crop で作る(実装は L1136-1141)。

## 3. BlendPolicy 5 方式

### 3.1 hardMask

$$
M = M_s
$$

鋭い境界で、つなぎ目が出やすい。風景の輪郭を最も優先する。

### 3.2 alphaBlend

$$
M = \mathcal{G}_{2.5\times s}(M_s)
$$

$s$ はサンプリング倍率。固定小半径のぼかしで境界を滑らかにする。

### 3.3 featherBlend

$$
M = \mathcal{G}_{f_{px}}(M_s)
$$

UI の featherRadius で遷移帯の幅を変えられる。

### 3.4 exposureMerge

まず地上の露出を補正する([adjustGroundExposure](../../Astrux/ImageStackProcessor.swift#L1129)、実装は L1129-1134):

$$
\mathrm{EV} = -0.4 + 1.2\,c,\qquad
G'(x) = 2^{\mathrm{EV}}\,G(x)
$$

$c\in[0,1]$ は exposureCompensation(UI スライダー 0.0...1.0、既定 0.35)。feather 相当のマスクで $I=MS+(1-M)G'$ を合成する(L216-219、L1096-1101)。地上が暗い場合に段差を埋める。

### 3.5 luminanceGuidedBlend

sky の輝度でマスクを補間する方式。[blendSkyAndGround](../../Astrux/ImageStackProcessor.swift#L1078) 内の処理は次の順で行う(実装は L1103-1124)。

1. sky を colorControls(saturation 0)で無彩色化する(L1104-1106)。
2. gammaAdjust power 0.72 でガンマ圧縮する(L1108-1110):

$$
L = \mathrm{Gray}(S)^{0.72}
$$

3. luminanceMask を作り(L1111)、skyMask と softenedSkyMask の 2 枚を $L$ で補間する(L1114-1118):

$$
M = L\,\mathcal{G}_{f_{px}}(M_s) + (1-L)\,M_s
$$

境界から離れた領域ではぼかしたマスクと元のマスクが同じ値になるため、$L$ の影響が消える。暗い空でも地上側の画像は混ざらない。実装のコメントに「Both masks agree away from the boundary, so luminance cannot leak ground into dark sky.」とある(L1113)。輝度は反転させない。星芯を最も優先したいときの方式だ。

### 3.6 合成本体

[blendSkyAndGround](../../Astrux/ImageStackProcessor.swift#L1078) は、sky と ground を 1 枚に重ねた opaqueSky(composited(over:)+crop、L1087)を sky 側の入力にする(実装は L1078-1127)。exposureMerge のときは background を adjustGroundExposure に通し(L1096-1101)、それ以外は ground をそのまま使う。最後に blendWithMask(input: opaqueSky, background: ground, mask: $M$) で合成する(L1089-1094、L1121-1124)。

### 3.7 ストリップ処理との関係

大きな画像は横帯に分割してレンダリングする(buildStackedImage の renderImage+stripImage、L183-228)。マスクとブレンドは帯ごとに適用されるが、sky と ground が完全に空のみ(soft.min==1 && hard.min==1)の帯ではブレンドを省略し(L200-207)、地面のみ(soft.max==0 && hard.max==0)の帯では exposureMerge の adjustGroundExposure だけを適用する(L216-219)。

## 4. UI パラメータ

| パラメータ | 範囲(既定) | 実装 |
|---|---|---|
| featherRadius(featherBlend 用) | 0.004...0.05 step 0.002(0.018) | [StackSettingsStepView.swift](../../Astrux/contents/StackSettingsStepView.swift#L180) L180-189 |
| exposureCompensation(exposureMerge 用) | 0.0...1.0 step 0.05(0.35) | [StackSettingsStepView.swift](../../Astrux/contents/StackSettingsStepView.swift#L191) L191-199 |
| weightedStarBoost(weightedMean 用) | 1.0...2.0 step 0.05(1.3) | [StackSettingsStepView.swift](../../Astrux/contents/StackSettingsStepView.swift#L173) L173-176 |

ポリシーの既定値は [Models.swift](../../Astrux/Models.swift#L501) の blendPolicy = .alphaBlend(L501)。初心者プリセットは [BeginnerPreset](../../Astrux/Models.swift#L195) がポリシーも含めて一括設定する(実装は L195-260)。

| プリセット | blendPolicy | featherRadius | exposureCompensation |
|---|---|---|---|
| milkyWayEmphasis | luminanceGuidedBlend | 0.016 | 0.45 |
| noiseMinimum | featherBlend | 0.022 | 0.30 |
| astroBalanced(既定) | alphaBlend | 0.018 | 0.35 |
| landscapePriority | hardMask | 0.012 | 0.22 |

## 5. 設計上の意図

- マスク主導で空地の意味的分離を維持する。
- 露出補正を合成ポリシーに組み込み、地上の暗部と明部の破綻を抑える。
- 合成後に全体を再調整・平滑化せず、各領域で選んだ統合方式の結果を保つ。

## 6. 不採用アルゴリズムと理由

1. 固定アルファ一発合成
   - $M=\mathrm{const}$ では地平線形状を反映できず不自然。
2. 強ぼかし一択
   - 境界ディテールが失われ、前景が溶ける。
3. 露出補正なし合成
   - 空地の輝度段差が残り、継ぎ目が目立つ。
4. 輝度マスクの反転
   - luminanceGuidedBlend で空を暗いほどマスク 1 にする案。地上が暗い空に漏れるのを避けるため、実装は反転させない(§3.5 のコメント L1120)。

## 7. 実運用の目安

- 境界段差が出る: alphaBlend / featherBlend
- 地上が暗い: exposureMerge + exposureCompensation を上げる
- 星芯優先: luminanceGuidedBlend
- 風景輪郭優先: hardMask

## 8. 計算量

画素数を $P$ とする。

| 処理 | 計算量 | 実装 |
|---|---|---|
| opaqueSky 合成 | O(P) | [blendSkyAndGround](../../Astrux/ImageStackProcessor.swift#L1087) |
| マスクぼかし | O(P) | [softenedMask](../../Astrux/ImageStackProcessor.swift#L1136) |
| 輝度マスク(無彩色化+ガンマ) | O(P) | [blendSkyAndGround](../../Astrux/ImageStackProcessor.swift#L1104) |
| blendWithMask | O(P) | [blendSkyAndGround](../../Astrux/ImageStackProcessor.swift#L1121) |
| 露出補正 | O(P) | [adjustGroundExposure](../../Astrux/ImageStackProcessor.swift#L1129) |

すべての処理が画素数に線形で、全体も O(P)。空間計算量は中間画像( opaqueSky・マスク数枚・輝度マスク)ぶんで O(P) だ。
