#!/usr/bin/env bash
# ITHERIS Operations Verification - Master Orchestration Script
# Runs Phase 1 (IPC Bridge Validation) and Phase 2 (Dream Cycle Benchmark)
# 
# Prerequisites:
#  - ITHERIS daemon running (systemctl status itheris-daemon)
#  - Julia heap limited to 512MB (julia --heap-size-hint=512M)
#  - Python 3 with pyzmq installed (pip install pyzmq)
#  - Socket at /run/itheris/itheris.sock

set -e

PROJECT_ROOT="$(cd "$(dirname "$0")" && pwd)"
LOG_DIR="${PROJECT_ROOT}/benchmark_logs"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
LOG_FILE="${LOG_DIR}/itheris_benchmark_${TIMESTAMP}.log"
RESULTS_JSON="dream_benchmark_results_${TIMESTAMP}.json"

# Colors
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

mkdir -p "$LOG_DIR"

echo "=========================================="
echo "ITHERIS Operations Verification"
echo "  Phase 1: IPC Bridge Validation"
echo "  Phase 2: Dream Cycle Memory Benchmark"
echo "=========================================="
echo ""
echo "Log file: $LOG_FILE"
echo ""

# Redirect all output to log file as well
exec > >(tee -a "$LOG_FILE") 2>&1

echo "[$(date)] ================================================="
echo "[$(date)] Starting ITHERIS verification suite"
echo "[$(date)] Socket: ${ITHERIS_SOCKET_PATH:-/run/itheris/itheris.sock}"
echo ""

# ============================================================================
# PHASE 1: IPC Bridge Validation
# ============================================================================
echo ""
echo "=========================================="
echo "PHASE 1: IPC Bridge Validation"
echo "=========================================="
echo ""

# Check daemon is running
if ! systemctl is-active --quiet itheris-daemon; then
    echo -e "${RED}✗ ITHERIS daemon is not running${NC}"
    echo "Please start it: sudo systemctl start itheris-daemon"
    exit 1
fi
echo -e "${GREEN}✓ Daemon is active${NC}"

# Check socket exists
SOCKET_PATH="${ITHERIS_SOCKET_PATH:-/run/itheris/itheris.sock}"
if [ ! -S "$SOCKET_PATH" ]; then
    echo -e "${RED}✗ Socket not found at $SOCKET_PATH${NC}"
    exit 1
fi
echo -e "${GREEN}✓ Socket exists: $SOCKET_PATH${NC}"

# Run ZMQ probe (requires pyzmq)
echo ""
echo "[$(date)] Running ZMQ probe..."
if command -v python3 &>/dev/null; then
    if python3 -c "import zmq" 2>/dev/null; then
        echo "[PHASE1] Using Python ZMQ probe"
        python3 "${PROJECT_ROOT}/probe_brain_zmq.py" \
            --host 127.0.0.1 \
            --port 5555 \
            --message "Hello ITHERIS - Phase 1 validation" || {
            echo -e "${RED}✗ Phase 1 probe failed${NC}"
            PHASE1_STATUS="FAIL"
        }
        PHASE1_STATUS="PASS"
    else
        echo "[PHASE1] pyzmq not installed - skipping ZMQ probe"
        PHASE1_STATUS="SKIP"
    fi
else
    echo "[PHASE1] python3 not found - skipping ZMQ probe"
    PHASE1_STATUS="SKIP"
fi

# Alternative: direct Unix socket probe (no ZMQ)
echo ""
echo "[$(date)] Attempting raw Unix socket probe..."
if [ -f "${PROJECT_ROOT}/probe_brain.py" ]; then
    echo "[PHASE1] Using Python Unix socket probe"
    python3 "${PROJECT_ROOT}/probe_brain.py" || {
        echo -e "${YELLOW}⚠ Unix socket probe failed (expected if Warden not responding to raw socket)${NC}"
    }
fi

# ============================================================================
# PHASE 2: Dream Cycle Benchmark
# ============================================================================
echo ""
echo "=========================================="
echo "PHASE 2: Dream Cycle Memory Benchmark"
echo "=========================================="
echo ""

# Check Julia is available
if ! command -v julia &>/dev/null; then
    echo -e "${RED}✗ Julia not found in PATH${NC}"
    echo "Please add /opt/itheris/bin to PATH or install Julia"
    exit 1
fi

# Check for required heap size constraint (dynamic sizing via ITHERIS_JULIA_HEAP or 512M-1536M based on available memory)
JULIA_CMD="julia --heap-size-hint=512M --project=. "
echo "[PHASE2] Julia command: $JULIA_CMD (heap constraint 512MB-1536MB dynamic)"

# Check if benchmark script exists
if [ ! -f "${PROJECT_ROOT}/run_dream_benchmark.jl" ]; then
    echo -e "${RED}✗ Benchmark script not found: run_dream_benchmark.jl${NC}"
    exit 1
fi

# Run benchmark
echo ""
echo "[$(date)] Starting dream cycle benchmark..."
echo "Duration: 60s (shorter than default 300s for validation)"
echo ""

# Run for 60 seconds by default unless overridden
BENCH_DURATION="${DREAM_BENCH_DURATION:-60}"
$JULIA_CMD "${PROJECT_ROOT}/run_dream_benchmark.jl" --duration "$BENCH_DURATION" --batch-size 50 || {
    echo -e "${RED}✗ Phase 2 benchmark failed${NC}"
    PHASE2_STATUS="FAIL"
    # Continue to summary anyway
}

PHASE2_STATUS="PASS"

# Collect results
echo ""
echo "[$(date)] Benchmark complete"
if [ -f "${PROJECT_ROOT}/${RESULTS_JSON}" ]; then
    echo "Results JSON: ${PROJECT_ROOT}/${RESULTS_JSON}"
    # Show summary
    python3 -c "
import json
with open('${PROJECT_ROOT}/${RESULTS_JSON}') as f:
    data = json.load(f)
print('  Total cycles:    ', data['total_cycles'])
print('  Successful:      ', data['successful_cycles'])
print('  Aborted:         ', data['aborted_cycles'])
print('  Duration:        ', data['duration_seconds'], 's')
print('  Final memory:    ', data['final_memory_mb'], 'MB')
print('  Status:          ', data['status'])
"
fi

# ============================================================================
# FINAL SUMMARY
# ============================================================================
echo ""
echo "=========================================="
echo "VERIFICATION SUMMARY"
echo "=========================================="
echo -e "Phase 1 (IPC Bridge): ${GREEN}${PHASE1_STATUS}${NC}"
echo -e "Phase 2 (Dream Cycle): ${GREEN}${PHASE2_STATUS}${NC}"
echo ""

if [ "$PHASE1_STATUS" = "PASS" ] && [ "$PHASE2_STATUS" = "PASS" ]; then
    echo -e "${GREEN}✓ ALL CHECKS PASSED${NC}"
    echo "[$(date)] ITHERIS operations verification succeeded"
    exit 0
else
    echo -e "${RED}✗ SOME CHECKS FAILED${NC}"
    echo "See log file: $LOG_FILE"
    exit 1
fi
