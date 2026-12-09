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

## 2. 星検出（Native DoG）
```mermaid
flowchart TD
    A[入力画像] --> B[縮小とグレースケール化]
    B --> C[小sigma/大sigmaガウシアンぼかし]
    C --> D[DoG応答生成 max small-large 0]
    D --> E[動的閾値 mean+k*std]
    E --> F[ホットピクセル除外]
    F --> G[局所最大マスク]
    G --> H[連結成分ラベリング]
    H --> I[成分特徴量計測]
    I --> J{採択条件判定}
    J -->|通過| K[星候補として採用]
    J -->|除外| L[候補棄却]
    K --> M[brightness順で整列]
    M --> N[Step1表示へ供給]
```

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

## 4. 地上境界推定（GroundEstimator）
```mermaid
flowchart TD
    A[入力画像] --> B[縮小と輝度化]
    B --> C[候補y範囲を設定]
    C --> D[縦エッジ/領域コントラスト/横罰則スコア]
    D --> E[DPで連続境界を最適化]
    E --> F{信頼度判定}
    F -->|高い| G[経路を平滑化 median+moving average]
    F -->|低い| H[Fallback 行エネルギー推定]
    G --> I[pointCountへ補間]
    H --> I
    I --> J[境界制御点をUIへ反映]
```

## 5. 補足
- 数式ベースの詳細は以下を参照
  - stack-algorithm.md
  - star-detection-algorithm.md
  - blending-algorithm.md
  - other-algorithms.md
