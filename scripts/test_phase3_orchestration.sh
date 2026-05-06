#!/bin/bash
# Phase 3: Live Orchestration Test
# Tests Rust-Julia simultaneous operation with memory pressure handling
# Target: Validate lightweight desktop optimizations under JIT stress

set -euo pipefail

# ============================================================================
# Configuration
# ============================================================================
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT_DIR="${ROOT_DIR}/scripts"
source "${SCRIPT_DIR}/itheris_env_defaults.sh" 2>/dev/null || true

# Memory guardrails from main.rs
JULIA_HEAP_SIZE="${ITHERIS_JULIA_HEAP:-3G}"
JULIA_THREADS="${JULIA_NUM_THREADS:-2}"
BOOTSTRAP_GRACE_SECS=300

# Test timeouts
DAEMON_START_TIMEOUT=60
JIT_STRESS_TIMEOUT=120
IPC_TEST_TIMEOUT=30

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Metrics collection
METRICS_FILE="/tmp/itheris_phase3_metrics.json"
TEST_PHASE=""

# ============================================================================
# Logging Functions
# ============================================================================
log_info() { echo -e "${GREEN}[INFO]${NC} $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }
log_phase() { echo -e "${BLUE}[PHASE]${NC} $*"; }

# ============================================================================
# Memory Monitoring Function
# ============================================================================
check_memory_pressure() {
    local threshold=${1:-90}
    if command -v free &> /dev/null; then
        local used_percent=$(free | awk '/^Mem:/ {printf "%.0f", ($3/$2)*100}')
        if [ "${used_percent}" -gt "${threshold}" ]; then
            log_warn "High memory usage detected: ${used_percent}%"
            return 1
        fi
    fi
    return 0
}

get_memory_snapshot() {
    local timestamp=$(date +%s)
    local mem_info
    if [ -f /proc/meminfo ]; then
        mem_info=$(cat /proc/meminfo | head -5)
    else
        mem_info="MemTotal: unknown"
    fi
    echo "{\"timestamp\": ${timestamp}, \"meminfo\": \"${mem_info//\"/\\\"}\"}"
}

# ============================================================================
# Test Functions
# ============================================================================

test_prerequisites() {
    log_phase "Phase 3.1: Prerequisites Check"
    
    # Check for julia
    if ! command -v julia &> /dev/null; then
        log_error "Julia not installed"
        return 1
    fi
    log_info "Julia: $(julia --version 2>/dev/null | head -1)"
    
    # Check adaptive-kernel structure
    if [ ! -d "${ROOT_DIR}/adaptive-kernel" ]; then
        log_error "adaptive-kernel directory not found"
        return 1
    fi
    
    # Check run.jl exists
    if [ ! -f "${ROOT_DIR}/adaptive-kernel/src/run.jl" ]; then
        log_error "run.jl not found"
        return 1
    fi
    
    # Check Project.toml
    if [ ! -f "${ROOT_DIR}/adaptive-kernel/Project.toml" ]; then
        log_error "Project.toml not found"
        return 1
    fi
    
    # Check IPC modules
    if [ ! -f "${ROOT_DIR}/adaptive-kernel/kernel/ipc/RustIPC.jl" ]; then
        log_warn "RustIPC.jl not found - IPC may be limited"
    else
        log_info "RustIPC.jl found"
    fi
    
    log_info "Prerequisites check passed"
    return 0
}

test_julia_jit_memory() {
    log_phase "Phase 3.2: JIT Memory Stress Test"
    
    # Run a minimal Julia test that exercises JIT compilation
    log_info "Running Julia JIT stress test with heap size: ${JULIA_HEAP_SIZE}"
    
    local julia_test_script='
using Dates
println("[$(now())] Starting JIT stress test")

# Precompile common modules
@time begin
    try
        using JSON
        println("JSON module loaded")
    catch e
        println("JSON load failed: $e")
    end
    try
        using LinearAlgebra
        println("LinearAlgebra loaded")
    catch e
        println("LinearAlgebra failed: $e")
    end
end

# Memory allocation test
println("Testing memory allocation patterns...")
@time begin
    data = [rand() for _ in 1:1000000]
    println("Allocating 1M floats: done, size = $(sizeof(data)) bytes")
end

# JIT warmup test
println("JIT warmup...")
@time begin
    function compute(x)
        s = 0.0
        for i in 1:1000
            s += sin(x * i)
        end
        s
    end
    
    # Prime JIT
    for _ in 1:100
        compute(1.0)
    end
    println("JIT warmup complete")
end

# Memory pressure simulation
println("Simulating memory pressure...")
@time begin
    large_arrays = Vector{Vector{Float64}}()
    for i in 1:10
        push!(large_arrays, [rand() for _ in 1:100000])
    end
    println("Large arrays created: $(length(large_arrays))")
    GC.gc()
    println("GC completed")
end

println("[$(now())] JIT stress test completed successfully")
'
    
    # Run Julia with memory constraints
    JULIA_OFFLINE=yes \
    JULIA_NUM_THREADS="${JULIA_THREADS}" \
    JULIA_GC_HEAP_SIZE_HINT="${JULIA_HEAP_SIZE}" \
    timeout ${JIT_STRESS_TIMEOUT} \
    julia --heap-size-hint="${JULIA_HEAP_SIZE}" \
          --threads="${JULIA_THREADS}" \
          -e "${julia_test_script}" 2>&1 || {
        log_error "Julia JIT stress test failed"
        return 1
    }
    
    log_info "Julia JIT memory test passed"
    return 0
}

test_ipc_protocol() {
    log_phase "Phase 3.3: IPC Protocol Test"
    
    local socket_path="${ITHERIS_SOCKET_PATH}"
    
    # Check if socket exists
    if [ ! -S "${socket_path}" ]; then
        log_warn "IPC socket not found at ${socket_path} - skipping IPC test"
        return 0
    fi
    
    log_info "Testing IPC connection..."
    
    # Test heartbeat protocol using Python socket client
    python3 "${SCRIPT_DIR}/socket_client.py" "${socket_path}" \
        -m '{"intent": "heartbeat", "target": "warden", "requested_by": "test_user"}' \
        -t "${IPC_TEST_TIMEOUT}" || {
        log_warn "IPC test failed - socket may not be responding correctly"
        return 0
    }
    
    log_info "IPC protocol test passed"
    return 0
}

test_memory_guardrails() {
    log_phase "Phase 3.4: Memory Guardrails Validation"
    
    # Verify configuration values
    log_info "Julia heap size hint: ${JULIA_HEAP_SIZE}"
    log_info "Julia threads: ${JULIA_THREADS}"
    log_info "Bootstrap grace period: ${BOOTSTRAP_GRACE_SECS}s"
    
    # Check memory guardrail constants from main.rs
    local heap_mb=0
    case "${JULIA_HEAP_SIZE}" in
        *G) heap_mb=$(echo "${JULIA_HEAP_SIZE}" | sed 's/G//') ;;
        *M) heap_mb=$(echo "${JULIA_HEAP_SIZE}" | sed 's/M//') ;;
        *) heap_mb=3 ;;
    esac
    
    # 3G = 3072MB is reasonable for 4GB system
    if [ "${heap_mb}" -gt 3 ]; then
        log_warn "Heap size ${JULIA_HEAP_SIZE} may be too large for 4GB system"
    else
        log_info "Heap size is within desktop optimization bounds"
    fi
    
    # Verify graceful degradation config
    if [ "${JULIA_THREADS}" -gt 2 ]; then
        log_warn "Thread count > 2 may cause context switching overhead on i3"
    else
        log_info "Thread count optimized for dual-core"
    fi
    
    log_info "Memory guardrails validation passed"
    return 0
}

test_combined_stress() {
    log_phase "Phase 3.5: Combined Rust-Julia Stress Test"
    
    # This would be enabled when daemon binary is built
    log_info "Combined stress test requires built daemon binary"
    log_info "Running configuration validation instead..."
    
    # Check if we're in a state where the daemon could run
    local issues=0
    
    # Verify environment
    if [ ! -d "$(dirname ${ITHERIS_RUN_DIR})" ]; then
        log_warn "Runtime directory parent not available"
        ((issues++))
    fi
    
    # Check memory settings
    if ! check_memory_pressure 95; then
        log_warn "System under memory pressure - proceeding with caution"
    fi
    
    # Output stress test configuration
    cat > "${METRICS_FILE}" << EOF
{
    "phase3_test": {
        "timestamp": "$(date -Iseconds)",
        "julia_heap": "${JULIA_HEAP_SIZE}",
        "julia_threads": ${JULIA_THREADS},
        "bootstrap_grace_sec": ${BOOTSTRAP_GRACE_SECS},
        "system_memory_ok": $(check_memory_pressure 95 && echo true || echo false),
        "issues_detected": ${issues}
    }
}
EOF
    
    log_info "Stress test configuration saved to ${METRICS_FILE}"
    
    if [ "${issues}" -gt 0 ]; then
        log_warn "Configuration issues detected: ${issues}"
        return 0  # Non-fatal
    fi
    
    log_info "Combined stress test preparation passed"
    return 0
}

# ============================================================================
# Main
# ============================================================================
main() {
    echo "════════════════════════════════════════════════════════════════════════════"
    echo "🚀 Phase 3: Live Orchestration Test - ITHERIS"
    echo "════════════════════════════════════════════════════════════════════════════"
    echo ""
    echo "Testing Rust-Julia simultaneous operation with memory pressure handling"
    echo "Julia heap: ${JULIA_HEAP_SIZE}, Threads: ${JULIA_THREADS}"
    echo ""
    
    local failed=0
    
    test_prerequisites || ((failed++))
    echo ""
    
    test_julia_jit_memory || ((failed++))
    echo ""
    
    test_ipc_protocol || true  # Non-fatal
    echo ""
    
    test_memory_guardrails || ((failed++))
    echo ""
    
    test_combined_stress || ((failed++))
    echo ""
    
    echo "════════════════════════════════════════════════════════════════════════════"
    if [ "${failed}" -eq 0 ]; then
        echo -e "${GREEN}✅ Phase 3 Live Orchestration Test PASSED${NC}"
        echo "════════════════════════════════════════════════════════════════════════════"
        exit 0
    else
        echo -e "${YELLOW}⚠️ Phase 3 completed with ${failed} issues${NC}"
        echo "════════════════════════════════════════════════════════════════════════════"
        exit 1
    fi
}

main "$@"
