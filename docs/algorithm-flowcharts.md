# アルゴリズムフローチャート

このドキュメントは、主要アルゴリズムの処理順を俯瞰するための図解集です。

## 1. Stackパイプライン
```mermaid
flowchart TD
    A[入力画像群] --> B[Orientation正規化とExtent統一]
    B --> C[星ベースアライン]
    C --> D[空領域露出正規化]
    D --> E{Sky StackMode}
    E -->|mean/median| F[ロバスト平均系統合]
    E -->|max/percentile| G[強調系統合]
    E -->|sigma clip/weighted| H[外れ値抑制系統合]
    F --> I[Denoise Anchor混合]
    G --> I
    H --> I
    I --> J[地上Stack生成]
    J --> K[BlendPolicyで空地合成]
    K --> L[輝度アンカー]
    L --> M[ピーク抑制]
    M --> N[空限定2-passノイズ低減]
    N --> O[星領域の軽い復元]
    O --> P[最終出力]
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
    M --> N[Step1表示/アライン用途へ供給]
```

## 3. 合成（BlendPolicy）
```mermaid
flowchart TD
    A[Sky Stack結果] --> D
    B[Ground Stack結果] --> E
    C[ブラシマスク] --> F[Ground/Skyマスク生成]
    A --> G[Star Mask生成]
    F --> H{BlendPolicy}
    G --> H
    D[Sky前処理] --> H
    E[Ground前処理] --> H
    H -->|hardMask| I[二値寄り切替]
    H -->|alpha/feather| J[ソフトマスク合成]
    H -->|exposureMerge| K[地上EV補正+ソフト合成]
    H -->|luminanceGuided| L[輝度誘導+星優先ゲート]
    I --> M[合成結果]
    J --> M
    K --> M
    L --> M
    M --> N[輝度アンカー]
    N --> O[ピーク抑制]
    O --> P[空限定デノイズ+星復元]
    P --> Q[出力]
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
