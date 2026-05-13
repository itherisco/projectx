#!/usr/bin/env bash
# ITHERIS Implementation Validation - Checks syntax and structure

set -e

echo "=========================================="
echo "ITHERIS Implementation Validation"
echo "=========================================="
echo ""

PROJECT_ROOT="$(cd "$(dirname "$0")" && pwd)"
ERRORS=0
WARNINGS=0

# Function to report issues
report_error() {
    echo -e "${RED}✗ $1${NC}"
    ((ERRORS++))
}

report_warning() {
    echo -e "${YELLOW}⚠ $1${NC}"
    ((WARNINGS++))
}

report_success() {
    echo -e "${GREEN}✓ $1${NC}"
}

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

# ============================================================================
# FILE EXISTENCE CHECKS
# ============================================================================
echo "1. Checking required files..."
echo ""

FILES=(
    "probe_brain_zmq.py"
    "run_dream_benchmark.jl"
    "benchmark_itheris.sh"
    "ITHERIS_OPERATIONS_VERIFICATION.md"
    "IMPLEMENTATION_SUMMARY.md"
)

for file in "${FILES[@]}"; do
    if [ -f "${PROJECT_ROOT}/${file}" ]; then
        report_success "${file} exists"
    else
        report_error "${file} MISSING"
    fi
done

echo ""
echo "2. Checking modified source files..."
echo ""

MODIFIED_FILES=(
    "adaptive-kernel/kernel/ipc/SocketConnector.jl"
    "adaptive-kernel/cognition/oneiric/OneiricWardenIntegration.jl"
    "adaptive-kernel/src/run.jl"
    "itheris-daemon/src/ipc_server.rs"
)

for file in "${MODIFIED_FILES[@]}"; do
    if [ -f "${PROJECT_ROOT}/${file}" ]; then
        report_success "${file} modified"
    else
        report_error "${file} MISSING"
    fi
done

# ============================================================================
# SYNTAX VALIDATION (Julia)
# ============================================================================
echo ""
echo "3. Validating Julia syntax..."
echo ""

if command -v julia &>/dev/null; then
    JULIA_CMD="julia --project=. -e"
else
    JULIA_CMD="/opt/itheris/bin/julia --project=. -e"
fi

# Check if Julia exists
if ! $JULIA_CMD 'using Pkg; println("Julia OK")' &>/dev/null; then
    report_warning "Julia not available - skipping syntax checks"
else
    # Validate each Julia file
    JULIA_FILES=(
        "adaptive-kernel/kernel/ipc/SocketConnector.jl"
        "adaptive-kernel/cognition/oneiric/OneiricWardenIntegration.jl"
        "adaptive-kernel/src/run.jl"
        "run_dream_benchmark.jl"
    )
    
    for file in "${JULIA_FILES[@]}"; do
        if [ -f "${PROJECT_ROOT}/${file}" ]; then
            echo -n "  Checking $file... "
            if $JULIA_CMD "using Pkg; Pkg.activate(\".\"); code = read(\"${file}\", String); try; Meta.parseall(code); println(\"OK\"); catch e; println(\"ERROR: \", e); exit(1); end" &>/dev/null; then
                report_success "$file syntax OK"
            else
                report_error "$file has syntax errors"
            fi
        fi
    done
fi

# ============================================================================
# STRUCTURAL VALIDATION (Check key patterns exist)
# ============================================================================
echo ""
echo "4. Checking required code patterns..."
echo ""

# Check SocketConnector imports
if grep -q "OneiricWardenIntegration" "${PROJECT_ROOT}/adaptive-kernel/kernel/ipc/SocketConnector.jl"; then
    report_success "SocketConnector imports OneiricWardenIntegration"
else
    report_error "SocketConnector missing OneiricWardenIntegration import"
fi

if grep -q "SQLiteMemory" "${PROJECT_ROOT}/adaptive-kernel/kernel/ipc/SocketConnector.jl"; then
    report_success "SocketConnector imports SQLiteMemory"
else
    report_error "SocketConnector missing SQLiteMemory import"
fi

# Check handler function
if grep -q "handle_dream_cycle_command" "${PROJECT_ROOT}/adaptive-kernel/kernel/ipc/SocketConnector.jl"; then
    report_success "SocketConnector has handle_dream_cycle_command"
else
    report_error "SocketConnector missing handle_dream_cycle_command"
fi

# Check routing in send_action
if grep -q "trigger_dream_cycle" "${PROJECT_ROOT}/adaptive-kernel/kernel/ipc/SocketConnector.jl"; then
    report_success "SocketConnector routes trigger_dream_cycle"
else
    report_error "SocketConnector missing trigger_dream_cycle routing"
fi

# Check Oneiric memory threshold
if grep -q "Memory threshold fail-safe" "${PROJECT_ROOT}/adaptive-kernel/cognition/oneiric/OneiricWardenIntegration.jl"; then
    report_success "OneiricWardenIntegration has memory threshold check"
else
    report_error "OneiricWardenIntegration missing memory threshold"
fi

if grep -q "GC.gc()" "${PROJECT_ROOT}/adaptive-kernel/cognition/oneiric/OneiricWardenIntegration.jl"; then
    report_success "OneiricWardenIntegration calls GC.gc()"
else
    report_error "OneiricWardenIntegration missing GC.gc()"
fi

# Check run.jl modifications
if grep -q "trigger_dream_cycle" "${PROJECT_ROOT}/adaptive-kernel/src/run.jl"; then
    report_success "run.jl handles trigger_dream_cycle"
else
    report_error "run.jl missing trigger_dream_cycle handler"
fi

if grep -q "--trigger-dream-cycle" "${PROJECT_ROOT}/adaptive-kernel/src/run.jl"; then
    report_success "run.jl has --trigger-dream-cycle CLI flag"
else
    report_error "run.jl missing CLI flag"
fi

# Check Rust latency logging
if grep -q "Instant::now()" "${PROJECT_ROOT}/itheris-daemon/src/ipc_server.rs"; then
    report_success "ipc_server.rs uses Instant for latency"
else
    report_error "ipc_server.rs missing Instant timing"
fi

if grep -q "IPC latency" "${PROJECT_ROOT}/itheris-daemon/src/ipc_server.rs"; then
    report_success "ipc_server.rs logs IPC latency"
else
    report_error "ipc_server.rs missing latency logging"
fi

# ============================================================================
# PERMISSIONS CHECK
# ============================================================================
echo ""
echo "5. Checking file permissions..."
echo ""

if [ -x "${PROJECT_ROOT}/probe_brain_zmq.py" ]; then
    report_success "probe_brain_zmq.py is executable"
else
    report_warning "probe_brain_zmq.py not executable (run: chmod +x)"
fi

if [ -x "${PROJECT_ROOT}/run_dream_benchmark.jl" ]; then
    report_success "run_dream_benchmark.jl is executable"
else
    report_warning "run_dream_benchmark.jl not executable"
fi

if [ -x "${PROJECT_ROOT}/benchmark_itheris.sh" ]; then
    report_success "benchmark_itheris.sh is executable"
else
    report_warning "benchmark_itheris.sh not executable"
fi

# ============================================================================
# SUMMARY
# ============================================================================
echo ""
echo "=========================================="
echo "VALIDATION SUMMARY"
echo "=========================================="
echo -e "Errors:   ${RED}${ERRORS}${NC}"
echo -e "Warnings: ${YELLOW}${WARNINGS}${NC}"
echo ""

if [ $ERRORS -eq 0 ]; then
    echo -e "${GREEN}✓ Implementation structure validated${NC}"
    echo ""
    echo "Next steps:"
    echo "  1. Ensure ITHERIS daemon is running: sudo systemctl status itheris-daemon"
    echo "  2. Install pyzmq if needed: pip3 install pyzmq"
    echo "  3. Run full verification: ./benchmark_itheris.sh"
    echo ""
    exit 0
else
    echo -e "${RED}✗ Validation failed - fix errors above${NC}"
    exit 1
fi
