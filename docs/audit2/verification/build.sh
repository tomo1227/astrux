#!/bin/bash
# 監査用ハーネスのビルド。本番ソースを作業ディレクトリへコピーし、
# アクセス修飾子 `private` だけを外してコンパイルする(計算ロジックは変更しない)。
# 使い方: docs/audit2/verification/build.sh <作業ディレクトリ>
set -euo pipefail
work="${1:?work directory required}"
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
mkdir -p "$work/src" "$work/bin"
find "$work/src" -name '*.swift' -delete
(cd "$root/Astrux" && find . -name '*.swift' ! -name AstruxApp.swift) | while read -r f; do
  out="$work/src/$(echo "${f#./}" | tr '/' '_')"
  case "$f" in
    ./processing/*|./ImageStackProcessor.swift)
      sed -E 's/^( *)(private|fileprivate) (nonisolated |static |struct |enum |func |let |var |typealias |final )/\1\3/' "$root/Astrux/$f" > "$out" ;;
    *) cp "$root/Astrux/$f" "$out" ;;
  esac
done
cp "$here/harness.swift" "$work/src/main.swift"
xcrun metal -fcikernel -ffast-math -c "$root/Astrux/processing/StackResamplingKernel.metal" -o "$work/bin/k.air" &
metal_pid=$!
xcrun swiftc -O -whole-module-optimization -swift-version 5 -default-isolation MainActor \
  -enable-upcoming-feature NonisolatedNonsendingByDefault \
  "$work"/src/*.swift -o "$work/bin/harness"
wait "$metal_pid"
xcrun metallib -cikernel "$work/bin/k.air" -o "$work/bin/default.metallib"
