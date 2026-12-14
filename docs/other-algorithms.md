# その他アルゴリズム詳細

## 1. 地上境界推定（GroundEstimator）
対象実装:
- Astrux/GroundEstimator.swift

フローチャート:
- algorithm-flowcharts.md の「4. 地上境界推定（GroundEstimator）」

### 1.1 目的
空と地上の境界ライン $y(x)$ を自動推定し、手動ブラシ編集の初期値にする。

### 1.2 スコア関数
候補点 $(x,y)$ のスコアを

$$
S(x,y)=1.15E_v(x,y)+0.85C_{reg}(x,y)-0.25E_h(x,y)+B_{mode}(y)
$$

と定義。
- $E_v$: 上下差分（縦エッジ）
- $C_{reg}$: 上側帯と下側帯の輝度コントラスト
- $E_h$: 左右差分（罰則）
- $B_{mode}$: variant依存の事前バイアス

### 1.3 DP最適化
連続性つき最大化:

$$
\mathrm{DP}(x,y)=S(x,y)-w_p|y-y_0|+
\max_{k:\,|k-y|\le J}
\left(\mathrm{DP}(x-1,k)-w_s|k-y|\right)
$$

- $y_0$: 期待高度（mode依存）
- $w_p$: priorWeight
- $w_s$: smoothPenalty
- $J$: maxJump

最終列で最大値を選び、backtrackで境界経路を復元する。

### 1.4 信頼度判定
経路スコア平均が閾値未満ならfallbackへ切替。閾値は画像コントラスト依存。

### 1.5 平滑化とサンプリング
- median filter
- moving average
- 線形補間でUI制御点へ変換

## 2. Fallback境界推定
行エネルギー:

$$
E_{row}(y)=\frac{1}{W}\sum_x |I(x,y+1)-I(x,y)|
$$

しきい値以上の行で重み付き平均:

$$
\hat{y}=\frac{\sum_{y\in\mathcal{Y}} y\,E_{row}(y)}{\sum_{y\in\mathcal{Y}}E_{row}(y)}
$$

全制御点を $\hat{y}$ で初期化する。

## 3. ブラシマスク編集
対象実装:
- Astrux/ContentView.swift
- Astrux/ImageStackProcessor.swift

内部マスク値を $m_t(p)\in[0,1]$、ブラシ半径を $R$、中心から距離を $d$ とすると、

$$
\phi(d)=\max\left(0,1-\frac{d^2}{R^2}\right)^{1.1}
$$

paint/eraseで

$$
m_{t+1}(p)=\mathrm{clamp}\left(m_t(p) \pm \eta\phi(d),\ 0,1\right)
$$

を適用する（$\eta$ は brushStrength）。マスクは384×384で保持し、連続する入力点の間も塗る。
ブラシの距離はプレビュー画像の縦横比を考慮し、表示とスタック時にはマスクを補間する。
旧128×128マスクは読み込み時に拡大し、向きを復元してから編集する。

Undo/Redoはストローク単位スナップショットで管理。

## 4. 星選択Undo/Redo（Step1）
対象実装:
- Astrux/ContentView.swift

検出結果配列全体を履歴化し、
- 点トグル
- 全解除
- 再検出

をUndo対象として扱う。再検出後に前回検出へ戻せる。

## 5. 変換評価補助
対象実装:
- Astrux/ImageStackProcessor.swift

最近傍誤差

$$
d_j^2 = \|\hat{q}_j-q_j\|^2
$$

から inlier と MSE を算出し、並進残差平均で微調整:

$$
\Delta t = \frac{1}{K}\sum_{j\in\mathrm{inlier}}(q_j-\hat{q}_j)
$$

## 6. メタデータ・向き補正
対象実装:
- Astrux/ContentView.swift
- Astrux/TypeExtensions.swift

- 入力時にorientationを内部正立化
- 出力時にorientationメタデータを正立へ統一
- 回転操作時は画像・マスク・関連状態を整合的に更新

## 7. 不採用アルゴリズムと理由
1. 境界推定を単一行エネルギーのみで常用
- 局所ノイズに弱く、複雑地形で不安定。

2. 連続性拘束なしの列独立推定
- 境界がギザギザになりやすい。

3. フル解像度ブラシ編集
- モバイル環境で描画/メモリ負荷が高く、操作性が低下。

4. 完全自動境界のみ
- 複雑前景での破綻時に救済不能。

5. 光学フロー主体アライン
- ノイズと非剛体前景の影響を受けやすく、星景用途で安定性が低い。
