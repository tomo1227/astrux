# ss_composite_test Flow Script (Swift)

このディレクトリには、Rust に依存せず Swift のみで空マスク生成と合成まで実行するスクリプトがあります。

## Files

- run_ss_composite.swift
- detection_ground.swift

## Default Behavior

以下の流れを実行します。

1. detection_ground.swift で空マスク生成
2. 空: max stack / 地上: mean stack
3. マスクで合成して JPEG 出力

## Usage

ドライラン:

```bash
./tools/swift/ss_composite_flow/run_ss_composite.swift --dry-run
```

実行:

```bash
./tools/swift/ss_composite_flow/run_ss_composite.swift
```

主な引数:

- --input-dir
- --output
- --max-dimension
- --max-images
- --stack-mode
- --ground-stack-mode
- --reference-mode
- --save-ground-mask
- --dry-run
- --help

## Note

この環境では swift コマンドが見つからないため、実行検証は未完了です。
Swift が入った環境ではそのまま実行できます。
