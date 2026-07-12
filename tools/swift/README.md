
## CLIツールの使い方

このリポジトリには、Swift スクリプトとして以下の3ツールが入っています。

- star_detect: 星の検出と JSON 出力
- ground_detect: 星情報から地上マスク生成
- star_stack: 空と地上を合成してスタック

実行はプロジェクトルートで行ってください。

### 1. star_detect

入力画像から星を検出し、描画画像と JSON を出力します。

```bash
/usr/bin/env swift -O tools/swift/star_detect/main.swift \
  testdata/stack/img1.jpg \
  output/star_detect_preview.jpg \
  --output-json output/star_detect.json \
  --max-dimension 1536
```

主なオプション:

- --output-json: 検出結果 JSON の保存先
- --max-dimension: 検出時のみ縮小する最大辺
- --sigma-small / --sigma-large / --threshold / --min-distance: DoG 検出パラメータ

### 2. ground_detect

star_detect が出力した JSON を必須入力として、地上マスク画像を作成します。

```bash
/usr/bin/env swift -O tools/swift/ground_detect/main.swift \
  testdata/stack/img1.jpg \
  output/ground_mask.png \
  --stars output/star_detect.json \
  --analysis-max-dimension 1500
```

主なオプション:

- --stars: star_detect の JSON (必須)
- --analysis-max-dimension: 解析時の最大辺

### 3. star_stack

複数画像を入力し、参照画像と参照星 JSON、地上マスクを使って合成スタックします。

```bash
/usr/bin/env swift -O tools/swift/star_stack/main.swift \
  testdata/stack \
  output/stacked.png \
  --reference-image testdata/stack/img1.jpg \
  --reference-stars output/star_detect.json \
  --ground-mask output/ground_mask.png \
  --stack-mode sigma-clip \
  --ground-stack-mode mean \
  --ground-feather 5
```

主なオプション:

- --reference-image: 基準画像 (必須)
- --reference-stars: 参照星 JSON (必須)
- --ground-mask: 地上マスク (必須)
- --stack-mode / --ground-stack-mode: スタック方式

### パイプライン例

```bash
# 1) 星検出
/usr/bin/env swift -O tools/swift/star_detect/main.swift testdata/stack/img1.jpg output/star_detect_preview.jpg --output-json output/star_detect.json --max-dimension 1536

# 2) 地上マスク作成
/usr/bin/env swift -O tools/swift/ground_detect/main.swift testdata/stack/img1.jpg output/ground_mask.png --stars output/star_detect.json --analysis-max-dimension 1500

# 3) スタック
/usr/bin/env swift -O tools/swift/star_stack/main.swift testdata/stack output/stacked.png --reference-image testdata/stack/img1.jpg --reference-stars output/star_detect.json --ground-mask output/ground_mask.png
```
