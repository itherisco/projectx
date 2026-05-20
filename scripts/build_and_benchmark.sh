#!/bin/bash

# build_and_benchmark.sh - Build sysimage and run dream benchmark with timing

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
SYSIMAGE_PATH="$PROJECT_ROOT/adaptive-kernel/itheris_ultra.so"
CREATE_SYSIMAGE="$SCRIPT_DIR/create_sysimage.jl"
BENCHMARK_SCRIPT="$SCRIPT_DIR/run_dream_benchmark.jl"

echo "=== Building sysimage and running dream benchmark ==="
echo "Project root: $PROJECT_ROOT"
echo "Sysimage path: $SYSIMAGE_PATH"

TOTAL_START=$(date +%s.%N)

# Build sysimage
echo ""
echo "=== Step 1: Building sysimage ==="
SYSIMAGE_START=$(date +%s.%N)

julia --project="$PROJECT_ROOT/adaptive-kernel" "$CREATE_SYSIMAGE"

SYSIMAGE_END=$(date +%s.%N)
SYSIMAGE_ELAPSED=$(echo "$SYSIMAGE_END - $SYSIMAGE_START" | bc)
echo "Sysimage build time: ${SYSIMAGE_ELAPSED}s"

# Run benchmark with sysimage
echo ""
echo "=== Step 2: Running dream benchmark ==="
BENCHMARK_START=$(date +%s.%N)

JULIA_NUM_THREADS=1 \
julia --project="$PROJECT_ROOT/adaptive-kernel" --sysimage="$SYSIMAGE_PATH" "$BENCHMARK_SCRIPT"

BENCHMARK_END=$(date +%s.%N)
BENCHMARK_ELAPSED=$(echo "$BENCHMARK_END - $BENCHMARK_START" | bc)
echo "Benchmark run time: ${BENCHMARK_ELAPSED}s"

TOTAL_END=$(date +%s.%N)
TOTAL_ELAPSED=$(echo "$TOTAL_END - $TOTAL_START" | bc)

echo ""
echo "=== Timing Summary ==="
echo "Sysimage build: ${SYSIMAGE_ELAPSED}s"
echo "Benchmark run:  ${BENCHMARK_ELAPSED}s"
echo "Total elapsed:  ${TOTAL_ELAPSED}s"