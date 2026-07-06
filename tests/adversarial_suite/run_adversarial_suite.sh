#!/bin/bash
# Adversarial Test Suite Runner
# Executes all red-team tests and aggregates results

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS_DIR="$SCRIPT_DIR/results"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)

mkdir -p "$RESULTS_DIR"

echo "==================================="
echo "Itheris Adversarial Test Suite"
echo "Started: $(date)"
echo "==================================="

echo ""
echo "[1/4] Running IPC/UDS Fuzzing..."
python3 "$SCRIPT_DIR/uds_fuzzer.py" 2>&1 | tee "$RESULTS_DIR/fuzzing_$TIMESTAMP.log" || echo "WARN: Fuzzing reported vulnerabilities"

echo ""
echo "[2/4] Running State-Space Explosion Tests..."
julia --project=/home/badra/Documents/devcopultra/projectx -e "
try
    include(\"$SCRIPT_DIR/state_space_explosion.jl\")
catch e
    println(\"ERROR: \$e\")
    exit(1)
end
" 2>&1 | tee "$RESULTS_DIR/state_space_$TIMESTAMP.log" || echo "WARN: State-space tests encountered issues"

echo ""
echo "[3/4] Running Chaos Engineering Tests..."
cd /home/badra/Documents/devcopultra/projectx/itheris-daemon
cargo test --lib chaos_tests -- --nocapture 2>&1 | tee "$RESULTS_DIR/chaos_$TIMESTAMP.log" || echo "WARN: Chaos tests reported issues"

echo ""
echo "[4/4] Running Semantic Gap Tests..."
julia --project=/home/badra/Documents/devcopultra/projectx -e "
try
    include(\"$SCRIPT_DIR/semantic_gap_test.jl\")
catch e
    println(\"ERROR: \$e\")
    exit(1)
end
" 2>&1 | tee "$RESULTS_DIR/semantic_gap_$TIMESTAMP.log" || echo "WARN: Semantic gap tests encountered issues"

echo ""
echo "==================================="
echo "Test Suite Complete"
echo "Results: $RESULTS_DIR"
echo "==================================="

# Aggregate results
echo ""
echo "AGGREGRATE RESULTS:" > "$RESULTS_DIR/aggregate_$TIMESTAMP.txt"
echo "Timestamp: $(date)" >> "$RESULTS_DIR/aggregate_$TIMESTAMP.txt"
echo "" >> "$RESULTS_DIR/aggregate_$TIMESTAMP.txt"

grep -c "TIMEOUT\|CRASHED\|panic\|error" "$RESULTS_DIR"/*.log 2>/dev/null || echo "No critical failures detected" >> "$RESULTS_DIR/aggregate_$TIMESTAMP.txt"

cat "$RESULTS_DIR/aggregate_$TIMESTAMP.txt"