# その他のアルゴリズム詳細

星景写真のスタック処理で使う地上マスクの検出・編集と、画像の入出力を支える補助アルゴリズムをまとめる。星の検出は star-detection.md、画像の統合は blending.md、位置合わせの全体像は stack.md が担うため、この文書では各実装の数式と実装詳細に絞って説明する。

対象実装:
- [GroundMaskDetector.swift](../../Astrux/processing/GroundMaskDetector.swift#L1)
- [SAM3GroundMaskDetector.swift](../../Astrux/processing/SAM3GroundMaskDetector.swift#L1)
- [GroundBrushMask.swift](../../Astrux/processing/GroundBrushMask.swift#L1)
- [ContentView.swift](../../Astrux/ContentView.swift#L1732)
- [ImageStackProcessor.swift](../../Astrux/ImageStackProcessor.swift#L492)
- [StarAlignment.swift](../../Astrux/processing/StarAlignment.swift#L1)

フローチャート:
- [../algorithm-flowcharts.md](../algorithm-flowcharts.md) の「4. 地上マスクの生成」

## 1. ML による地上マスクの検出

空・水辺・人を分類するセグメンテーションモデルで地上領域を検出し、384×384 のマスクとして返す。地上マスクの用途(空と地面の別々のスタック方式、ブレンド時のフェザーなど)は [stack.md](./stack.md) を参照。

### 1.1 処理の流れ

```mermaid
flowchart LR
    A[ソース画像] --> B[384×384 へスケール+ImageNet 正規化]
    B --> C{推論エンジン}
    C -->|SAM 3| D[SAM3GroundMaskDetector]
    C -->|Core AI| E[Core AI 推論]
    E -- 失敗 --> F[Core ML 推論]
    D --> G[4 クラス logit から地面マスク化]
    F --> G
    G --> H[星位置の画素をクリア]
    H --> I[protectDetectedGround で境界帯を保護]
    I --> J[地面マスク 384×384]
```

### 1.2 入力の前処理

モデルへの入力は [makeInput](../../Astrux/processing/GroundMaskDetector.swift#L155) で作る(実装は L155-194)。解像度は既定 384 で、画像をアスペクト比ごとスケールして中央に置く。画素値は 0...1 に正規化したうえで、ImageNet 学習時の平均と標準偏差でチャンネルごとに標準化する:

$$
x'_{c}=\frac{x_c/255-\mu_c}{\sigma_c},\quad
\mu=(0.485,0.456,0.406),\quad
\sigma=(0.229,0.224,0.225)
$$

CHW 配列に並べ替えた float32 をモデル入力にする(L185-193)。

### 1.3 4 クラス logit の地面化

Core ML モデルの出力は 4 クラス logit で、[groundMask](../../Astrux/processing/GroundMaskDetector.swift#L196) が 384×384 の画素ごとに分類する(実装は L196-223)。クラスは 0=背景(空)、1=空(sky)、2=水辺(water)、3=人(person) である(L208-211)。ある画素が地面かどうかは、空クラスと非空クラスの数で決める:

$$
\mathrm{ground}(p)=
\begin{cases}
1 & \max(x_{\mathrm{bg}},x_{\mathrm{water}},x_{\mathrm{person}}) \ge x_{\mathrm{sky}} \\
0 & \text{otherwise}
\end{cases}
$$

つまり sky 以外のどれか 1 つでも sky と同点以上なら地面とする(L215)。これで空・水辺・人が重なって予測された画素は、水辺や人を優先して地面と分類される。マスク値は地面画素の面積比率を 0...255 に丸めたものだ(L218-219):

$$
M(p)=\mathrm{round}\left(\frac{255\cdot\mathrm{groundCount}(p)}{\mathrm{area}}\right)
$$

### 1.4 星位置の画素クリア

検出マスクが星を地面側に誤判定すると、スタック時に星が落とされる。そこで [excludingStars](../../Astrux/processing/GroundMaskDetector.swift#L40) が、UI で選択された星の中心をマスクから消す(実装は L40-61)。星中心を含む 2×2 画素をマスク 0 にしてから、左右両隣の画素も 0 にする(L51-58)。両隣まで消すのは、後段の補間が星位置を経由して地面の値を拾わないためというコメントが実装にある(L51)。

### 1.5 検出境界の保護

モデル出力の境界帯は信頼性が低い。[protectDetectedGround](../../Astrux/processing/GroundBrushMask.swift#L21) がマスクを膨張させて、検出された地面を保護する(実装は L21-52)。まず水平方向に幅 3 の最大値フィルタをかけ、それをさらに 2 倍に膨張する(L28-33)。次に垂直方向にも幅 3 の最大値フィルタをかける(L40-43)。膨張量の重みは解像度に比例する(L23、L47):

$$
w = \min\left(1,\frac{r}{1344}\right)\cdot\frac{m}{255}
$$

ここで $r$ はマスク解像度、$m$ は元のマスク値だ。膨張した値 $o=\min(255,2m)$ と元の値 $m$ をこの重みで混ぜる(L46-48):

$$
M' = o + (b_{\max}-o)\cdot w
$$

$b_{\max}$ は膨張後の近傍最大値。マスク値 48 未満の画素は膨張の対象外とする(L45)。拡大率が大きい低解像度マスクほど重みが強くなり、ブラシによる手動修正と同じ形状の保護を自動で行う。

### 1.6 推論エンジンのフォールバック

[detect](../../Astrux/processing/GroundMaskDetector.swift#L63) は 3 経路のフォールバックを持つ(実装は L63-128)。

1. 標準モデル: リポジトリ同梱の Core ML モデルで推論する。
2. SAM 3: arm64 かつ iOS 27 / macOS 27 以上で、モデルバンドルがあれば SAM3GroundMaskDetector.detect に委譲する(L79-81)。
3. Core ML 失敗時: Core AI 推論がエラーを返したら logger に記録してから Core ML で再試行する(L101-102)。キャンセル要求だけはそのまま再スローする(L97-98)。

モデル種別は [GroundDetectionModel.swift](../../Astrux/processing/GroundDetectionModel.swift#L1) が定義する(実装は L1-43)。標準モデルの `SkyWater-Seg` と SAM 3 の 2 種で、SAM 3 の利用条件(arm64・OS 27 以上・バンドル必須)は unavailabilityReason に書かれている(L18-42)。SAM 3 の入力解像度は [SAM3InputResolution.swift](../../Astrux/processing/SAM3InputResolution.swift#L1) の 336/672/1008 から選び、既定は最大解像度だ(L1-23)。

### 1.7 計算量

| 処理 | 計算量 | 実装 |
|---|---|---|
| 前処理(スケール+正規化) | O(384×384) | [makeInput](../../Astrux/processing/GroundMaskDetector.swift#L155) |
| 推論 | モデル依存(384×384 入力の 1 回) | [detect](../../Astrux/processing/GroundMaskDetector.swift#L63) |
| groundMask 化 | O(384×384) | [groundMask](../../Astrux/processing/GroundMaskDetector.swift#L196) |
| 星画素クリア | O(選択星数×4) | [excludingStars](../../Astrux/processing/GroundMaskDetector.swift#L40) |
| 境界保護 | O(384×384) | [protectDetectedGround](../../Astrux/processing/GroundBrushMask.swift#L21) |

推論が支配的で、マスク化と後処理は入力画素数に対して線形。空間計算量も O(384×384×4 クラス) で、logit 配列 1 枚ぶんが支配的だ。

## 2. SAM 3 による高精細地上マスク

標準モデルの上位互換。テキストプロンプトでセグメンテーションする SAM 3 モデルを使い、境界の精度を上げるための前後処理を独自に持つ。

### 2.1 処理の流れ

```mermaid
flowchart LR
    A[ソース画像] --> B[8 方向ミラーパッド]
    B --> C[正規化+スケール]
    C --> D[image_encode で特徴抽出]
    E[sky.json プロンプト 32 トークン] --> F[text_encode]
    D --> G[detect 関数]
    F --> G
    G --> H[semantic_seg ロジット]
    H --> I[sigmoid+双線形でマスク化]
    I --> J{境界タイル精緻化}
    J -- 低信頼タイルあり --> K[タイルごとに高解像度再推論]
    K --> L[積分画像で重み付き合成]
    J -- なし --> M[384×384 マスク]
    L --> M
```

### 2.2 ミラーパッドによる入力拡張

境界付近の推論品質を上げるため、[makeInput](../../Astrux/processing/SAM3GroundMaskDetector.swift#L16) は画像の周囲に鏡像のパッドを貼る(実装は L16-33)。上下左右 8 方向のうち(dx,dy)≠(0,0) のすべてに画像を mirror して重ねる。パッド幅は画像の 10% で(L9、paddedExtent は insetBy(-0.1w,-0.1h))、パッド付き画像を [GroundMaskDetector.makeInput](../../Astrux/processing/GroundMaskDetector.swift#L155) に委譲して正規化する(L30-32)。標準モデルと違い、この経路の正規化は平均・偏差とも 0.5 になる。

### 2.3 プロンプトと推論

[detect](../../Astrux/processing/SAM3GroundMaskDetector.swift#L37) はバンドル内の sky.json からテキストプロンプトを読み、32 トークンに満たなければ失敗にする(L40-43)。モデルは `image_encode`・`text_encode`・`detect` の 3 関数を持ち(L49-51)、Neural Engine を優先する SpecializationOptions を付けて AIModel を作る(L45-47)。image_encode の出力を backbone_features として detect 関数に渡し、semantic_seg のロジット [1,1,H,W] を受け取る(L69-102)。float16 と float32 のどちらで来ても floatArray で float32 に統一する(L80-82、[floatArray](../../Astrux/processing/SAM3GroundMaskDetector.swift#L118))。

### 2.4 ロジットからマスクへ

出力ロジットは SAM 3 が空側を正、地面側を負で出すため、[groundMask](../../Astrux/processing/SAM3GroundMaskDetector.swift#L255) は確率を次の式で計算する(実装は L255-300):

$$
P(\mathrm{ground}) = \frac{1}{1+\exp(z)}
$$

$z$ はモデル出力のロジット。$z<0$ が地面側なので、標準モデルとは符号の向きが逆になる(L267)。ロジット平面上で双線形補間してから確率に変換し、マスク値は clamp(0,1)×255 を丸めたものだ。座標の逆写像は、パッド率を考慮して次の式でパッドを除いた元画像へ対応させる(L271-276):

$$
u = \frac{(x+0.5)/r + 0.1}{1+0.2}\cdot w - 0.5
$$

$r$ は推論解像度、$w$ は元画像の辺長。パッドを含めた入力全体を 1 とみなした座標系から、パッドを除いた範囲へ縮めている。

### 2.5 境界タイル精緻化

全体を 1 回の推論で処理するため、境界付近の解像度が足りない画素が出る。[boundaryTiles](../../Astrux/processing/SAM3GroundMaskDetector.swift#L152) は、空と地面のどちらも含むタイルだけを検出して高解像度で再推論する(実装は L152-182)。画像を 4×4 のタイルに分割し、各タイルのコア領域は col×res/4..<(col+1)×res/4、クロップ範囲はコアの中心に clamp する(L155-166)。タイル内の分類はマスク値で判定する(L170-171):

- 空: 値 64 未満
- 地面: 値 192 超

両方を含むタイルだけを、全体推論と同じ解像度で 1 タイルぶん再推論する(L108-113)。タイルの imageRect は Y 反転を含む変換を持ち(L137-150、L146)、コア領域の正規化座標からパッドを除いた画素座標へ対応する。

タイルごとの結果は [RefinementAccumulator](../../Astrux/processing/SAM3GroundMaskDetector.swift#L184) が積分画像で合成する(実装は L184-253)。コア領域の地面画素数 ground と面積 area から、信頼度の重みを計算する(L240-243):

$$
w = \min\left(1,\ 5\cdot\frac{\min(\mathrm{ground},\ \mathrm{area}-\mathrm{ground})}{\mathrm{area}}\right)
$$

ground が 0 か area と等しいタイルは片側のみなので、スキップする(guard L241)。重みはタイルのコア境界から feather 距離(=res/32)で滑らかに 0 へ落ちる(L245-248)。最終的なマスク値は、元の全体推論とタイル推論をこの重みで混ぜる(L250-252):

$$
M' = \mathrm{round}\big(M\cdot(1-w) + M_{\mathrm{tile}}\cdot w\big)
$$

### 2.6 計算量

| 処理 | 計算量 | 実装 |
|---|---|---|
| 全体推論 | O(1) 回のモデル実行 | [detect](../../Astrux/processing/SAM3GroundMaskDetector.swift#L104) |
| タイル再推論 | 最大 16 回(通常は数回) | [boundaryTiles](../../Astrux/processing/SAM3GroundMaskDetector.swift#L108) |
| マスク化+補間 | O(res²) | [groundMask](../../Astrux/processing/SAM3GroundMaskDetector.swift#L255) |
| 積分画像 | O(res²) 構築、各画素 O(1) | [RefinementAccumulator](../../Astrux/processing/SAM3GroundMaskDetector.swift#L184) |

推論が支配的で、全体で 1+タイル数回のモデル実行になる。積分画像のおかげで、合成はタイル数に比例し画素数の自乗にはならない。

## 3. ブラシマスク編集

検出された地面マスクは、手動ブラシで修正できる。マスクの解像度は 384×384([ContentView.swift](../../Astrux/ContentView.swift#L78) の brushMaskResolution、L78)。

### 3.1 塗布の数式

[paint](../../Astrux/processing/GroundBrushMask.swift#L54) はマスク解像度の座標系でブラシを適用する(実装は L54-88)。ブラシ中心から距離 $d$、半径 $r$ の画素に対する強度は:

$$
\phi(d)=\left(\max\left(0,\ 1-\frac{d^2}{r^2}\right)\right)^{1.1}
$$

指数 1.1 により、中心で 1・境界で 0 に滑らかに落ちるプロファイルになる(L81)。強度は strength を掛けて加算(塗り)または減算(消し)する(L84):

$$
m_{t+1}(p)=\mathrm{clamp}\left(m_t(p)\ \pm\ \mathrm{strength}\cdot\phi(d),\ 0,\ 1\right)
$$

塗りは既存値への min、消しは max(0,−) で合成するため、1 回のストロークで値が 1 を超えない。ブラシは線分として扱い、線分への射影距離 $d$ を使う(L76-79)。連続する入力点の間も補間されるため、素早いストロークでも点線にならない。

### 3.2 アスペクト比とマスク座標

UI の入力点は正規化座標(0...1)で渡るため、[applyBrush](../../Astrux/ContentView.swift#L1773) は aspectRatio(=画像の高さ/幅)を入力点の y に掛けてから paint に渡す(実装は L1773-1804)。これで表示上の円形ブラシがマスク解像度でも円形に対応する。マスクは表示とスタック時に拡大される。スタック側では [makeGroundMask](../../Astrux/ImageStackProcessor.swift#L1241) が、ブラシマスクをターゲット解像度へスケール+平行移動+クロップする(実装は L1241-1279)。この拡大は補間なしの生マスクで行い、ここではぼかしを入れない。

### 3.3 検出結果とブラシの統合

手動ストロークと自動検出の結果は、[protectDetectedGround](../../Astrux/processing/GroundBrushMask.swift#L21) を介して統合される。検出完了時([detectGround](../../Astrux/ContentView.swift#L1732)、実装は L1732-1771)の流れは次のとおり。

1. ブラシの描画途中があれば確定する(finishBrushStroke)。
2. 現在のマスクを originalMask として退避する。
3. GroundMaskDetector.detect で ML 検出を実行する。
4. 除外星(ユーザーが選択した星)を検出マスクから消す(excludingStars)。
5. 検出マスクに protectDetectedGround を適用する。
6. 結果を新しいマスクとして適用し、履歴に積む(applyBrushMask)。

つまり検出はマスクの上書きであり、手動修正は検出結果に対して行う。旧 128×128 マスクは [upscaleLegacy](../../Astrux/processing/GroundBrushMask.swift#L11) で 384×384 に最近接拡大してから編集する(実装は L11-19)。

### 3.4 計算量

| 処理 | 計算量 | 実装 |
|---|---|---|
| 1 ストロークの塗布 | O(ストローク長×半径²/画素) | [paint](../../Astrux/processing/GroundBrushMask.swift#L54) |
| マスク全体 | O(384×384) 空間 | [GroundBrushMask](../../Astrux/processing/GroundBrushMask.swift#L1) |
| 検出境界の保護 | O(384×384) | [protectDetectedGround](../../Astrux/processing/GroundBrushMask.swift#L21) |
| スタック時のスケール | O(ターゲット画素数) | [makeGroundMask](../../Astrux/ImageStackProcessor.swift#L1241) |

ブラシ適用は半径の自乗に比例する。384×384 のマスク上では半径数十画素でも 1 ストロークあたり数千画素の更新で済み、UI の 0.05 秒間隔のオーバーレイ更新([ContentView.swift](../../Astrux/ContentView.swift#L79) の brushOverlayRefreshInterval、L79)に十分間に合う。

## 4. Undo/Redo

ブラシと星選択は、それぞれ独立した履歴を持つ。履歴の上限は 24 スナップショット([ContentView.swift](../../Astrux/ContentView.swift#L80) の brushHistoryLimit、L80)。

### 4.1 ブラシの Undo/Redo

- [beginBrushStrokeIfNeeded](../../Astrux/ContentView.swift#L1806): ストローク開始時に呼ぶ。実装は L1806-1810。
- [finishBrushStroke](../../Astrux/ContentView.swift#L1812): ストローク終了時にマスクが変わっていれば履歴に追加する(実装は L1812-1828)。上限 24 を超えると最も古い履歴を removeFirst で捨て、redo スタックをクリアする。
- [applyBrushMask](../../Astrux/ContentView.swift#L1830): マスクの置き換えを 1 か所に集約する(実装は L1830-1848)。履歴への記録の有無と、persist(プロジェクト保存)を行う。
- [undoBrushMask](../../Astrux/ContentView.swift#L1850): 最後の状態を redo スタックへ退避してから戻す(実装は L1850-1858)。
- [redoBrushMask](../../Astrux/ContentView.swift#L1860): undo と対称の操作(実装は L1860-1871)。redo 側にも上限チェックがある。

スナップショットはマスク全体のコピーなので、1 履歴ぶんの空間計算量は O(384×384)、履歴全体で最大 24 倍だ。

### 4.2 星選択の Undo/Redo

星選択(Step 1)も同様の履歴を持つ。スナップショットは検出結果の配列と検出時の最大辺長を保持する。

- [pushStarSelectionUndoSnapshotIfNeeded](../../Astrux/ContentView.swift#L1624): 変更前に現在の選択を履歴へ積む(実装は L1624-1637)。上限超過時は removeFirst、redo クリアはブラシと同じ。
- [undoStarSelection](../../Astrux/ContentView.swift#L1639): 現在の選択を redo へ push してから前の状態を復元する(実装は L1639-1652)。
- [redoStarSelection](../../Astrux/ContentView.swift#L1654): 逆方向の復元(実装は L1654-1668)。
- 再検出時([runStarDetectionIfNeeded](../../Astrux/ContentView.swift#L1675)、実装は L1675-1712)は、baseImage がなければ履歴ごとクリアする。

星選択の履歴も上限 24 で、1 履歴ぶんの空間計算量は O(検出星数) だ。

## 5. 星画像の位置合わせ

位置合わせの全体像(三角形照合、粗合わせの条件、シード戦略、フォールバック規則、領域別照合の採用条件、RANSAC の試行回数、ソルバ選択 UI など)は [stack.md](./stack.md) §1 に散文でまとまっている。この節では StarAlignment.swift 内部の数式に絞って補完する。

### 5.1 処理の流れ

```mermaid
flowchart LR
    A[参照フレーム決定] --> B[整列用 detectStars で星検出]
    B --> C[StarCentroid.measure で再計測]
    C --> D[StarRegistration で対応付け]
    D --> E[3 シードで refine 候補生成]
    E --> F{isBetter 判定}
    F -- 採用 --> G[粗対応での refine]
    G --> H[StarAlignment.refine<br/>RANSAC+3-fold CV]
    H --> I{needsGlobalRefinement}
    I -- yes --> J[refinePredictedAlignment]
    I -- 複数領域 --> K[refineRegionalAlignment]
    J --> L[最終 Mapping でワープ]
    K --> L
```

### 5.2 整列用の星検出(LoG 近似)

スタック時の整列には、star_detect.swift の DoG とは別物の検出器を [detectStars](../../Astrux/ImageStackProcessor.swift#L875) が持つ(実装は L875-965)。画像を colorControls で無彩色化し(L879-881)、gaussianBlur(radius 1.2)を 1 回かけたあと(L883-887)、BT.709 輝度

$$
Y = 0.2126R + 0.7152G + 0.0722B
$$

を求める(L897-900)。星のローパス版として、4 近傍ラプラシアンで LoG を近似する(L903-914):

$$
\mathrm{LoG}(x,y) = \max\left(0,\ 4Y(x,y)-Y(x\pm1,y)-Y(x,y\pm1)\right)
$$

閾値はマスク内画素の統計から決める(L916-927):

$$
T = \mu + 2.2\sigma
$$

$\mu$ と $\sigma$ はマスク内の LoG 平均と標準偏差。3×3 の厳密局所最大の点を星とみなし、同点のときは上か左を優先するタイブレークで決める(L938-948)。サブピクセル位置は、peakOffset が両隣の値から放物線補間で求める(L950-953、定義 L993-995):

$$
\delta = \frac{0.5\,(\mathrm{after}-\mathrm{before})}{2\,\mathrm{peak}-\mathrm{before}-\mathrm{after}}
$$

extent がない(整列用の)検出では、上位 maximumCount ?? 80 点を取る(L962)。その後 [spatiallyDistributedStars](../../Astrux/ImageStackProcessor.swift#L967) が 6×4=24 セルの空間分散をかける(実装は L967-981)。

### 5.3 RANSAC と 3-fold CV

StarAlignment の [consensus](../../Astrux/processing/StarAlignment.swift#L138) は RANSAC の繰り返しで最良の写像を探す(実装は L138-220)。最小サンプル数はパラメータ数の半分+1 で、similarity=3・affine=4・projective=5 だ(L141)。サンプルの採択条件は、拘束が global(全体照合)なら [Mapping.isPhysicallyPlausible](../../Astrux/processing/StarAlignment.swift#L568)、それ以外は isClose で判定する。inlier 半径は 2.0 px で固定(L140)。

試行回数の上限は [ransacIterationLimit](../../Astrux/processing/StarAlignment.swift#L232) が決める(実装は L232-242)。inlier 比率 ratio のとき、sampleCount 点がすべて inlier になる確率は

$$
p_{\mathrm{trial}} = \mathrm{ratio}^{\mathrm{sampleCount}}
$$

なので、全試行が外れる確率 $1-p_{\mathrm{trial}}$ を 0.01 未満に抑えるための試行回数は

$$
N = \left\lceil \frac{\log 0.01}{\log(1-p_{\mathrm{trial}})} \right\rceil
$$

下限 16・上限 256 回でクランプする。

候補の良さの判定には 3-fold CV を使う([private refine](../../Astrux/processing/StarAlignment.swift#L112)、実装は L112-136)。対応点を i%3 で 3 つに分け、2 折を訓練に 1 折を検証に使い、検証誤差の 90 パーセンタイル(p90)を精度指標にする(L125-133、p90 計算 L134)。p90 が 2px(対応点が 24 未満なら 1px)を超える写像は、偶然の一致とみなして候補から外す。写像の昇格条件は次のとおり:

- inliers が現行の best.matches+3 以上なら、p90 に関係なく採用
- そうでなければ、inliers ≥ best.matches かつ p90 ≤ min(0.8×bestP90, bestP90−0.15) のとき採用

後者は、支持が同程度でも検証誤差が 20% 以上か 0.15px 以上優れているときだけ入れ替えるという意味だ。

### 5.4 固定シードの擬似乱数

RANSAC は [固定シード](../../Astrux/processing/StarAlignment.swift#L197)の LCG(線形合同法)で乱数を生成する(実装は L197-206)。コメントに「Fixed seed keeps repeated stacks and previews reproducible.」とある。初期 state は 0x96c3_8520_9ffa_341b、乗数は 6_364_136_223_846_793_005(PCLMUL の定数)。同一入力なら試行列が毎回同じになるため、スタック結果の再現性が保たれる。Task.isCancelled が観測されたら即座に nil を返す。

### 5.5 MAD トリムによる精緻化

RANSAC で得た inlier に対し、[fit](../../Astrux/processing/StarAlignment.swift#L283) がロバストな再フィットを 3 パスで行う(実装は L283-302)。各パスで残差の中央値と MAD(中央絶対偏差)から外れ値の上限を

$$
\mathrm{limit} = \max\left(0.5,\ \mathrm{median}+3\times1.4826\times\mathrm{MAD}\right)
$$

としてトリムする。1.4826 は正規分布で MAD を標準偏差に換算する係数だ。中央値は [median](../../Astrux/processing/StarAlignment.swift#L304) で求める。

### 5.6 最小二乗ソルバ

写像の推定は [solve](../../Astrux/processing/StarAlignment.swift#L309) が行う(実装は L309-351)。対応点を重心とスケールで正規化し、similarity は行ベクトル [x, −y, 1, 0] / [y, x, 0, 1]、projective は [−ux, −uy] を係数とする線形系を立てる。projective の係数は恒等写像からの差分 1+p0 の形式でパラメータ化し(L332-340)、正規化したうえで [projectiveSystemIsWellConditioned](../../Astrux/processing/StarAlignment.swift#L353) が列ノルムの pivot 比を検査する(実装は L353-379)。pivot が最大列ノルムの 1e-8 未満なら退化として拒否する(L369)。

連立一次方程式の最小二乗解は 3 種類の実装から選べ、既定は QR 分解だ([solveLeastSquares](../../Astrux/processing/StarAlignment.swift#L381)、実装は L381-396)。

| ソルバ | 手法 | 実装 |
|---|---|---|
| .qr(既定) | Householder QR+後退代入 | [solveQRLeastSquares](../../Astrux/processing/StarAlignment.swift#L398) |
| .svd | 片側 Jacobi SVD、100 スイープ | [solveSVDLeastSquares](../../Astrux/processing/StarAlignment.swift#L444) |
| .normalEquations | 正規方程式+Gauss-Jordan | [solveNormalEquationsLeastSquares](../../Astrux/processing/StarAlignment.swift#L503) |

QR はノルム 1e-12 未満の列を打ち切り、SVD は σ 閾値 max(m,n)×1e-12 で打ち切る。正規方程式は部分ピボット選択で |pivot|>1e-8 を要求する。

### 5.7 Mapping の物理妥当性検査

推定された写像は [Mapping](../../Astrux/processing/StarAlignment.swift#L532) が検査を持つ(実装は L532-598)。[isPhysicallyPlausible](../../Astrux/processing/StarAlignment.swift#L568) は、画像内の 5 点で次をすべて確認する:

- 透視除算の分母 $w=1+p_6x+p_7y$ が 0.8...1.2 に収まる
- 行列式 det > 0(鏡像でない)
- 特異値が min ≥ 0.8・max ≤ 1.25(極端な伸縮でない)
- 回転角の絶対値が π/6(30°) 以下

上の条件を満たさなくても、カメラの純粋な回転 $KRK^{-1}$ で説明できる変換は採用する([CameraRotation](../../Astrux/processing/CameraRotation.swift))。

[isClose](../../Astrux/processing/StarAlignment.swift#L554) は粗合わせとの近さを 4 隅の w と距離で確認する(実装は L554-566)。[project](../../Astrux/processing/StarAlignment.swift#L538) は粗合わせを適用してから正規化座標で透視除算する(L538-546)。

### 5.8 registerImages の精緻化ループ

フレーム列の整列ループは [registerImages](../../Astrux/ImageStackProcessor.swift#L693) が担う(実装は L693-873)。シードは [alignmentSeeds](../../Astrux/ImageStackProcessor.swift#L498) が 3 種類作る(実装は L498-510)。

1. sequentialSeed: 前フレームのアンカーに対する推定をアフィン近似で合成する。
2. directSeed: 参照フレームとの直接照合(directPairs 付き)。
3. identity: 初期値なし。

各シードについて [refineAlignment](../../Astrux/ImageStackProcessor.swift#L512) が StarCentroid.measure で対を作り、重複を排除してから StarAlignment.refine に渡す(実装は L512-544)。失敗したら inlier 半径を 2 倍(+1)にして再試行し、32 px で打ち切る(L541-542)。

候補の採否は [isBetter](../../Astrux/ImageStackProcessor.swift#L766) が決める(実装は L766-773)。matches 数が現行より 3 以上多ければ無条件で勝ち、3 以上少なければ負け、同数帯では validationP90 を比較する。精緻化の要否は [needsGlobalRefinement](../../Astrux/ImageStackProcessor.swift#L562) が usesCoarseCorrespondences か validationP90>0.5 で判定する(実装は L562-565)。要なら [refinePredictedAlignment](../../Astrux/ImageStackProcessor.swift#L581) が逆ホモグラフィで参照星を射影して refineGlobally する(実装は L581-600)。4 象限それぞれに 6 点以上あるときは [makeRegionalRegistrations](../../Astrux/ImageStackProcessor.swift#L567) で領域別の照合を作り(実装は L567-579)、[refineRegionalAlignment](../../Astrux/ImageStackProcessor.swift#L602) が領域精緻と全体精緻の両方を試して、対応数が増える結果だけを採用する(実装は L602-630)。

### 5.9 計算量

星数を $n$、RANSAC 試行数を $N$(最大 256)とする。

| 処理 | 計算量 | 実装 |
|---|---|---|
| 整列用星検出 | O(画素数) | [detectStars](../../Astrux/ImageStackProcessor.swift#L875) |
| 対応付け(三角形照合) | $O(n^2)$ 相当 | StarRegistration(stack.md §1) |
| RANSAC 1 試行 | O(sampleCount + n) | [consensus](../../Astrux/processing/StarAlignment.swift#L138) |
| RANSAC 全体 | O(N·n) | [consensus](../../Astrux/processing/StarAlignment.swift#L138) |
| 最小二乗 1 回 | O(m·n²)(QR) | [solveQRLeastSquares](../../Astrux/processing/StarAlignment.swift#L398) |
| fit 3 パス | O(n) | [fit](../../Astrux/processing/StarAlignment.swift#L283) |

全体では O(N·n + m·n²) で、n は 24〜256 程度に制限されるため実用上は十分速い。空間計算量は対応点と logit に比例する O(n) だ。

## 6. 画像の入出力

### 6.1 normalizedCIImage

[normalizedCIImage](../../Astrux/ImageStackProcessor.swift#L1038) は、ファイルから読んだ画像を EXIF orientation を考慮した正立 CIImage にする(実装は L1038-1051)。macOS は image.normalizedCIImage が orientation を処理する。iOS は cgImage か ciImage のどちらかから CIImage を作り、orientation プロパティに応じて oriented で回転する。以降の整列・マスク処理はすべてこの正立座標系で行う。

### 6.2 fitToExtent

[fitToExtent](../../Astrux/ImageStackProcessor.swift#L1053) は CIImage をターゲット extent に合わせてスケール+中央クロップする(実装は L1053-1080)。スケール比は max(sx, sy) で、|scale−1| ≥ 0.001 のときだけ lanczosScaleTransform を適用する。誤差が 0.1% 未満なら無処理で通す。

## 7. 不採用アルゴリズムと理由

1. 動的計画法による地上境界推定(GroundEstimator)
   - 旧実装。行エネルギーと DP で境界 y(x) を自動推定していたが、誤検出時の救済が手動ブラシに依存し、ML モデル(SkyWater-Seg)導入時に削除された。削除の経緯は commit 46b62b7(「GroundEstimator および関連する自動地面検出機能を削除」)にある。
2. 境界推定を単一行エネルギーのみで常用
   - 局所ノイズに弱く、複雑地形で不安定。
3. 連続性拘束なしの列独立推定
   - 境界がギザギザになりやすい。
4. フル解像度ブラシ編集
   - モバイル環境で描画/メモリ負荷が高く、操作性が低下。
5. 完全自动境界のみ
   - 複雑前景での破綻時に救済不能。
6. 光学フロー主体アライン
   - ノイズと非剛体前景の影響を受けやすく、星景用途で安定性が低い。
7. 整列時のランダムシード RANSAC
   - 実行ごとに結果が変わり、プレビューとスタックの不一致を招く。固定シード LCG(§5.4)を採用。
