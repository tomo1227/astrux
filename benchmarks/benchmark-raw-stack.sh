#!/bin/bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: benchmarks/benchmark-raw-stack.sh [options]

Options:
  --directory PATH       Image directory (default: ~/Desktop/astral)
  --algorithms LIST      Comma-separated algorithms (default: mean,median,sigma)
  --counts LIST          Comma-separated frame counts (default: 5,10,20)
  --runs N               Runs per algorithm/count (default: 1)
  --budget-mib N         Per-worker tile memory budget; 0 uses planner defaults
  --workers N            Worker limit; 0 uses planner defaults
  -h, --help             Show this help

Available algorithms:
  mean, weightedMean, median, max, min, sum, percentile, sigma,
  kappaSigmaClipping, percentileClipMean, madClipMean, medianSigmaClipMean,
  winsorizedSigmaClipMean, linearFitClipMean, generalizedESDMean,
  minHorizonNoise, maxHorizonAccuracy
EOF
}

directory="${HOME}/Desktop/astral"
algorithms="mean,median,sigma"
counts="5,10,20"
runs=1
budget_mib=0
workers=0

while (($#)); do
  case "$1" in
    --directory)
      directory="${2:?--directory requires a path}"
      shift 2
      ;;
    --algorithms)
      algorithms="${2:?--algorithms requires a comma-separated list}"
      shift 2
      ;;
    --counts)
      counts="${2:?--counts requires a comma-separated list}"
      shift 2
      ;;
    --runs)
      runs="${2:?--runs requires a positive integer}"
      shift 2
      ;;
    --budget-mib)
      budget_mib="${2:?--budget-mib requires a non-negative integer}"
      shift 2
      ;;
    --workers)
      workers="${2:?--workers requires a non-negative integer}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

for value in "$runs"; do
  [[ "$value" =~ ^[1-9][0-9]*$ ]] || { echo "--runs must be a positive integer" >&2; exit 2; }
done
for value in "$budget_mib" "$workers"; do
  [[ "$value" =~ ^[0-9]+$ ]] || { echo "Budget and workers must be non-negative integers" >&2; exit 2; }
done
[[ -d "$directory" ]] || { echo "Image directory not found: $directory" >&2; exit 2; }

IFS=, read -r -a algorithm_list <<< "$algorithms"
IFS=, read -r -a count_list <<< "$counts"
for count in "${count_list[@]}"; do
  [[ "$count" =~ ^[1-9][0-9]*$ ]] || { echo "Frame counts must be positive integers" >&2; exit 2; }
done

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/astrux-raw-stack.XXXXXX")"
trap 'rm -rf "$work"' EXIT

cd "$repo_root"
swiftc -O -whole-module-optimization -D STACK_BUDGET \
  "$script_dir/RawStackBenchmark.swift" \
  Astrux/processing/StackRejection.swift \
  Astrux/processing/StackRejectionParameters.swift \
  Astrux/processing/OutputDepth.swift \
  Astrux/processing/LinearStackImage.swift \
  Astrux/processing/ImageProcessingMemory.swift \
  Astrux/processing/StackMemoryPlanner.swift \
  Astrux/processing/StackProcessingScheduler.swift \
  Astrux/processing/StackPixelCombiner.swift \
  -o "$work/raw-stack-benchmark"

printf '%-25s %6s %4s %12s %12s %12s %12s\n' \
  "Algorithm" "Frames" "Run" "Prepare (s)" "Stack (s)" "CPU (s)" "Peak (MiB)"
for algorithm in "${algorithm_list[@]}"; do
  for count in "${count_list[@]}"; do
    for ((run = 1; run <= runs; run++)); do
      if [[ -t 2 ]]; then
        printf '\r計測中: %s %s枚 %s/%s\033[K' "$algorithm" "$count" "$run" "$runs" >&2
      fi
      if ! /usr/bin/time -l "$work/raw-stack-benchmark" "$algorithm" "$count" "$directory" \
        "$budget_mib" "$workers" >"$work/run.out" 2>"$work/run.err"; then
        if [[ -t 2 ]]; then printf '\r\033[K' >&2; fi
        cat "$work/run.out" "$work/run.err" >&2
        exit 1
      fi
      if [[ -t 2 ]]; then printf '\r\033[K' >&2; fi
      awk '
        /^[[:space:]]*[0-9.]+[[:space:]]+real[[:space:]]+[0-9.]+[[:space:]]+user[[:space:]]+[0-9.]+[[:space:]]+sys[[:space:]]*$/ { next }
        /^[[:space:]]*[0-9]+[[:space:]]+(maximum resident set size|average shared memory size|average unshared data size|average unshared stack size|page reclaims|page faults|swaps|block input operations|block output operations|messages sent|messages received|signals received|voluntary context switches|involuntary context switches|instructions retired|cycles elapsed|peak memory footprint)[[:space:]]*$/ { next }
        { print > "/dev/stderr" }
      ' "$work/run.err"
      result="$(grep '^RESULT,' "$work/run.out")"
      prepare="$(grep '^PREPARE,' "$work/run.out")"
      prepare_seconds="${prepare##*seconds=}"
      stack_seconds="$(printf '%s\n' "$result" | sed -E 's/.*stack_seconds=([^,]+).*/\1/')"
      cpu_seconds="${result##*cpu_seconds=}"
      peak_rss="$(awk '/maximum resident set size/ { print $1; exit }' "$work/run.err")"
      if [[ ! "$peak_rss" =~ ^[0-9]+$ ]]; then
        echo "Could not read maximum resident set size:" >&2
        cat "$work/run.err" >&2
        exit 1
      fi
      peak_mib="$(awk -v bytes="$peak_rss" 'BEGIN { printf "%.1f", bytes / 1048576 }')"
      printf '%-25s %6s %4s %12.3f %12.3f %12.3f %12s\n' \
        "$algorithm" "$count" "$run" "$prepare_seconds" "$stack_seconds" "$cpu_seconds" "$peak_mib"
    done
  done
done
