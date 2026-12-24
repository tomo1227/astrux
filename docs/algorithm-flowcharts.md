# アルゴリズムフローチャート

このドキュメントは、主要アルゴリズムの処理順を俯瞰するための図解集です。

## 1. Stackパイプライン
```mermaid
flowchart TD
    A[入力画像群] --> B[Orientation正規化とExtent統一]
    B --> C[星ベースアライン]
    C --> D[空の背景を正規化]
    D --> E[有効画素をSky StackModeで統合]
    B -->|地上マスクあり| F[星の変換を適用せずに地上背景を正規化]
    F --> G[有効画素をGround StackModeで統合]
    E -->|地上マスクなし| I[出力]
    E --> H[BlendPolicyで空地合成]
    G --> H
    H --> I
```

## 2. 星検出（DoG）
```mermaid
flowchart TD
    A[入力画像] --> B[星検出用に縮小]
    B --> C[小sigma/大sigmaガウシアンぼかし]
    C --> D[DoG応答生成 max small-large 0]
    D --> E[動的閾値 mean+2.2*std]
    E --> F[3x3厳密局所最大+タイブレーク]
    F --> G[ピーク重心で質量中心]
    G --> H{採択条件判定}
    H -->|通過| I[星候補として採用]
    H -->|除外| J[候補棄却]
    I --> K[brightness順で整列]
    K --> L[spatiallyDistributedStars で空間分散]
    L --> M[Step1表示へ供給]
```

詳細は [star-detection.md](algorithms/star-detection.md) を参照。

## 3. 合成（BlendPolicy）
```mermaid
flowchart TD
    A[Sky Stack結果] --> D
    B[Ground Stack結果] --> E
    C[ブラシマスク] --> F[Ground/Skyマスク生成]
    F --> H{BlendPolicy}
    D[Sky前処理] --> H
    E[Ground前処理] --> H
    H -->|hardMask| I[二値寄り切替]
    H -->|alpha/feather| J[ソフトマスク合成]
    H -->|exposureMerge| K[地上EV補正+ソフト合成]
    H -->|luminanceGuided| L[輝度で境界のぼかし量を調整]
    I --> M[合成結果]
    J --> M
    K --> M
    L --> M
    M --> Q[出力]
```

## 4. 地上マスクの生成
```mermaid
flowchart TD
    A[入力画像] --> B[384x384 へスケール+正規化]
    B --> C{推論エンジン}
    C -->|標準モデル| D[Core ML 推論]
    C -->|SAM 3| E[SAM3 高精細推論]
    D --> F[4 クラス logit から地面マスク化]
    E --> F
    F --> G[選択星の画素をクリア]
    G --> H[protectDetectedGround で境界帯を保護]
    H --> I{手動修正}
    I -->|ブラシ| J[paint/erase でマスク更新]
    I -->|そのまま| K[地面マスク確定]
    J --> K
```

詳細は [other-algorithms.md](algorithms/other-algorithms.md) を参照。

## 5. 補足
- 数式ベースの詳細は以下を参照
  - [stack.md](algorithms/stack.md)
  - [star-detection.md](algorithms/star-detection.md)
  - [blending.md](algorithms/blending.md)
  - [other-algorithms.md](algorithms/other-algorithms.md)
