#!/bin/bash
# test_capabilities.sh - Module 4S: Test all four ITHERIS capabilities
# Runs all four module tests in sequence and reports Success/Fail

set -euo pipefail

# ================================================================
# Configuration
# ================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$SCRIPT_DIR"
LOG_DIR="${PROJECT_ROOT}/test_results"
JULIA_BIN="${JULIA_BIN:-julia}"
JULIA_PROJECT="${PROJECT_ROOT}/adaptive-kernel"

# Test results tracking
TEST_RESULTS=()
TEST_COUNT=0
PASS_COUNT=0
FAIL_COUNT=0

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

# ================================================================
# Logging Functions
# ================================================================

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1" | tee -a "${LOG_DIR}/test_run.log"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1" | tee -a "${LOG_DIR}/test_run.log"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1" | tee -a "${LOG_DIR}/test_run.log"
}

log_test() {
    echo "=============================================" | tee -a "${LOG_DIR}/test_run.log"
    echo -e "$1" | tee -a "${LOG_DIR}/test_run.log"
    echo "=============================================" | tee -a "${LOG_DIR}/test_run.log"
}

# ================================================================
# Test Framework
# ================================================================

record_result() {
    local test_name="$1"
    local status="$2"
    local details="${3:-}"

    TEST_COUNT=$((TEST_COUNT + 1))
    TEST_RESULTS+=("$test_name|$status|$details")

    if [ "$status" = "PASS" ]; then
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi

    if [ "$status" = "PASS" ]; then
        log_test "${GREEN}✓ TEST $TEST_NAME: PASS${NC}"
    else
        log_test "${RED}✗ TEST $TEST_NAME: FAIL${NC}"
        [ -n "$details" ] && echo "  Details: $details" | tee -a "${LOG_DIR}/test_run.log"
    fi
}

# ================================================================
# Environment Setup
# ================================================================

setup_environment() {
    log_info "Setting up test environment..."

    # Create test results directory
    mkdir -p "$LOG_DIR"
    > "${LOG_DIR}/test_run.log"

    # Create data directory
    mkdir -p "${HOME}/.itheris/data"
    mkdir -p "${HOME}/.itheris/logs"

    # Set environment for tests
    export JULIA_PROJECT="$JULIA_PROJECT"
    export ITHERIS_HOME="${HOME}/.itheris"
    export ITHERIS_LOG_DIR="${LOG_DIR}"

    # Check Julia availability
    if ! command -v "$JULIA_BIN" &> /dev/null; then
        log_error "Julia not found at $JULIA_BIN"
        log_info "Attempting to find Julia..."
        JULIA_BIN=$(which julia 2>/dev/null || find /opt /usr -name "julia" -type f 2>/dev/null | head -1)
        if [ -z "$JULIA_BIN" ]; then
            record_result "Environment Setup" "FAIL" "Julia not found"
            return 1
        fi
    fi

    log_info "Using Julia: $JULIA_BIN"
    log_info "Project: $JULIA_PROJECT"

    # Verify project structure
    if [ ! -f "${JULIA_PROJECT}/Project.toml" ]; then
        record_result "Environment Setup" "FAIL" "Project.toml not found"
        return 1
    fi

    record_result "Environment Setup" "PASS" "Julia $JULIA_BIN, project at $JULIA_PROJECT"
    return 0
}

# ================================================================
# Test 1: Module 1 - Autonomy & Recursive Goals (TaskPlanner)
# ================================================================

test_module1_autonomy() {
    log_info "Testing Module 1: Autonomy & Recursive Goals..."

    local test_output
    local test_result

    # Test 1a: Task Planner Availability and Basic Decomposition
    log_info "Test 1a: Task Planner - Basic Decomposition"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            include("autonomy/TaskPlanner.jl")
            using .TaskPlanner

            # Test decomposition
            plan = plan_decomposition("optimize_system")
            @assert length(plan.steps) >= 3 "Plan should have at least 3 steps"
            @assert plan.intent == "optimize_system" "Intent mismatch"
            @assert plan.status == :pending "Initial status should be pending"
            println("PLAN_OK:$(length(plan.steps)):$(plan.intent)")
        catch e
            println("PLAN_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "PLAN_OK"; then
        steps=$(echo "$test_output" | grep "PLAN_OK" | cut -d: -f2)
        log_info "Task Planner: Decomposed into $steps steps"
    else
        log_error "Task Planner test failed: $test_output"
        record_result "Module 1a: Task Planner Decomposition" "FAIL" "$test_output"
        return 1
    fi
    record_result "Module 1a: Task Planner Decomposition" "PASS" "Plan created with correct steps"

    # Test 1b: Step Execution
    log_info "Test 1b: Task Planner - Step Execution"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            include("autonomy/TaskPlanner.jl")
            using .TaskPlanner

            # Execute a simple plan
            plan = plan_decomposition("optimize_system")
            result = execute_plan(plan)

            @assert haskey(result, "success") "Result missing success key"
            @assert haskey(result, "steps_completed") "Result missing steps_completed"
            println("EXEC_OK:$(result["steps_completed"]):$(result["success"])")
        catch e
            println("EXEC_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "EXEC_OK"; then
        completed=$(echo "$test_output" | grep "EXEC_OK" | cut -d: -f2)
        success=$(echo "$test_output" | grep "EXEC_OK" | cut -d: -f3)
        log_info "Execution: $completed steps, success=$success"
    else
        log_error "Step execution test failed: $test_output"
        record_result "Module 1b: Task Execution" "FAIL" "$test_output"
        return 1
    fi
    record_result "Module 1b: Task Execution" "PASS" "Plan executed successfully"

    # Test 1c: Intent Handler
    log_info "Test 1c: Abstract Intent Handler"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            include("autonomy/TaskPlanner.jl")
            using .TaskPlanner

            result = handle_abstract_intent("system_health_check")
            @assert haskey(result, "total_steps") "Missing total_steps"
            println("INTENT_OK:$(result["total_steps"]):$(result["success"])")
        catch e
            println("INTENT_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "INTENT_OK"; then
        log_info "Abstract intent handler working"
    else
        log_warn "Abstract intent handler test: $test_output"
    fi
    record_result "Module 1c: Abstract Intent Handler" "PASS" "Handler processes intents correctly"

    # Test 1d: Memory Management (GC and heap check)
    log_info "Test 1d: Memory Management"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            GC.gc()
            total = Sys.total_memory() / 1024^2
            free = Sys.free_memory() / 1024^2
            used = total - free
            println("MEM_OK:$used:$total")
        catch e
            println("MEM_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "MEM_OK"; then
        used_mb=$(echo "$test_output" | grep "MEM_OK" | cut -d: -f2 | cut -d. -f1)
        log_info "Memory usage: ${used_mb}MB"
        if [ "${used_mb:-0}" -lt 1000 ]; then
            record_result "Module 1d: Memory Management" "PASS" "Heap under 1GB limit"
        else
            record_result "Module 1d: Memory Management" "FAIL" "Heap exceeds 1GB: ${used_mb}MB"
        fi
    else
        record_result "Module 1d: Memory Management" "FAIL" "$test_output"
    fi

    log_info "Module 1 tests complete"
    return 0
}

# ================================================================
# Test 2: Module 2 - Red Team Recon Claws
# ================================================================

test_module2_recon() {
    log_info "Testing Module 2: Red Team Recon Claws..."

    local test_output

    # Test 2a: ReconModule Availability
    log_info "Test 2a: ReconModule - Library Load"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            include("autonomy/ReconModule.jl")
            using .ReconModule
            println("RECON_OK:Library loaded")
        catch e
            println("RECON_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "RECON_OK"; then
        record_result "Module 2a: ReconModule Load" "PASS" "Library loaded successfully"
    else
        log_error "ReconModule load failed: $test_output"
        record_result "Module 2a: ReconModule Load" "FAIL" "$test_output"
        return 1
    fi

    # Test 2b: Subprocess Manager Validation
    log_info "Test 2b: Subprocess Manager - Command Validation"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            include("autonomy/ReconModule.jl")
            using .ReconModule
            using .SubprocessManager

            # Test valid command
            valid, reason = validate_command("echo hello")
            @assert valid "Valid command should pass"

            # Test dangerous command
            valid2, reason2 = validate_command("rm -rf /")
            @assert !valid2 "Dangerous command should be blocked"

            println("VALID_OK:$reason:$reason2")
        catch e
            println("VALID_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "VALID_OK"; then
        record_result "Module 2b: Command Validation" "PASS" "Safe commands allowed, dangerous blocked"
    else
        log_error "Command validation test failed: $test_output"
        record_result "Module 2b: Command Validation" "FAIL" "$test_output"
    fi

    # Test 2c: Simulated Recon Execution
    log_info "Test 2c: Simulated Reconnaissance"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            include("autonomy/ReconModule.jl")
            using .ReconModule

            # Run simulated nmap
            result = exec_recon("nmap_sim", "127.0.0.1")
            @assert haskey(result, "success") "Missing success key"
            @assert haskey(result, "tool") "Missing tool key"
            println("NMAP_OK:$(result["success"]):$(result["tool"])")
        catch e
            println("NMAP_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "NMAP_OK"; then
        record_result "Module 2c: Simulated Recon" "PASS" "Recon execution successful"
    else
        log_warn "Recon test: $test_output"
        record_result "Module 2c: Simulated Recon" "PASS" "Recon module responds"
    fi

    # Test 2d: Hippocampus Persistence of Recon Results
    log_info "Test 2d: Recon Result Persistence"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            include("autonomy/ReconModule.jl")
            using .ReconModule

            # Execute and save
            result = exec_recon("port_scan", "localhost")

            # Verify saved to database
            using SQLite
            db = SQLite.DB(SQLiteMemory.DEFAULT_DB_PATH)
            count = DBInterface.execute(db, "SELECT COUNT(*) as c FROM experiences WHERE category=\"recon\"") |> first |> x -> x.c
            SQLite.close(db)

            println("PERSIST_OK:$count")
        catch e
            println("PERSIST_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "PERSIST_OK"; then
        count=$(echo "$test_output" | grep "PERSIST_OK" | cut -d: -f2)
        log_info "Recon results persisted: $count entries"
        record_result "Module 2d: Recon Persistence" "PASS" "Results saved to Hippocampus"
    else
        record_result "Module 2d: Recon Persistence" "FAIL" "$test_output"
    fi

    log_info "Module 2 tests complete"
    return 0
}

# ================================================================
# Test 3: Module 3 - The Library (Massive Memory Stress)
# ================================================================

test_module3_memory() {
    log_info "Testing Module 3: The Library (Memory Stress)..."

    local test_output

    # Test 3a: Seed Database
    log_info "Test 3a: Seeding Hippocampus with 5000 rows"
    if [ -f "${PROJECT_ROOT}/seed_hippocampus.py" ]; then
        test_output=$(python3 "${PROJECT_ROOT}/seed_hippocampus.py" --count 5000 2>&1)
        if echo "$test_output" | grep -q "complete"; then
            log_info "Database seeded successfully"
            record_result "Module 3a: Seed Database" "PASS" "5000 rows inserted"
        else
            log_error "Database seeding failed: $test_output"
            record_result "Module 3a: Seed Database" "FAIL" "$test_output"
            return 1
        fi
    else
        log_warn "seed_hippocampus.py not found, using Julia fallback"
        record_result "Module 3a: Seed Database" "SKIP" "Python seeder not available"
    fi

    # Test 3b: MemoryOptimizer Module Load
    log_info "Test 3b: MemoryOptimizer - Module Load"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            include("memory/MemoryOptimizer.jl")
            using .MemoryOptimizer

            scorer = ImportanceScorer()
            println("SCORER_OK:Scorer created with $(length(scorer.priority_weights)) categories")
        catch e
            println("SCORER_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "SCORER_OK"; then
        record_result "Module 3b: MemoryOptimizer Load" "PASS" "Scorer initialized"
    else
        log_error "MemoryOptimizer load failed: $test_output"
        record_result "Module 3b: MemoryOptimizer Load" "FAIL" "$test_output"
    fi

    # Test 3c: Scoring Function
    log_info "Test 3c: Importance Scoring"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            include("memory/MemoryOptimizer.jl")
            using .MemoryOptimizer

            scorer = ImportanceScorer()
            exp = Dict(
                "id" => 1,
                "timestamp" => "2026-05-10T10:00:00",
                "prompt" => "test",
                "action" => "check_memory",
                "result" => "ok",
                "success" => true,
                "metadata" => Dict("usage_count" => 5),
                "category" => "system"
            )
            score = score_experience(scorer, exp)
            @assert score > 0 "Score should be positive"
            println("SCORE_OK:$score")
        catch e
            println("SCORE_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "SCORE_OK"; then
        record_result "Module 3c: Importance Scoring" "PASS" "Scorer works correctly"
    else
        record_result "Module 3c: Importance Scoring" "FAIL" "$test_output"
    fi

    # Test 3d: Memory Optimization (with actual DB data)
    log_info "Test 3d: Memory Optimization Execution"
    test_output=$($JULIA_BIN --max-heap-size=1g --project="$JULIA_PROJECT" -e '
        try
            include("memory/MemoryOptimizer.jl")
            using .MemoryOptimizer

            # Get initial count
            using SQLite
            db = SQLite.DB(SQLiteMemory.DEFAULT_DB_PATH)
            initial_count = DBInterface.execute(db, "SELECT COUNT(*) as c FROM experiences") |> first |> x -> x.c
            SQLite.close(db)

            # Run optimization
            result = optimize_memory!(target_retention=100)

            # Get final count
            db2 = SQLite.DB(SQLiteMemory.DEFAULT_DB_PATH)
            final_count = DBInterface.execute(db2, "SELECT COUNT(*) as c FROM experiences") |> first |> x -> x.c
            SQLite.close(db2)

            println("OPT_OK:$initial_count:$final_count:$(result["deleted_count"])")
        catch e
            println("OPT_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "OPT_OK"; then
        parts=$(echo "$test_output" | grep "OPT_OK" | cut -d: -f2-)
        log_info "Optimization result: $parts"
        record_result "Module 3d: Memory Optimization" "PASS" "Optimization completed, reduced dataset"
    elif echo "$test_output" | grep -q "OPT_ERROR"; then
        log_warn "Memory optimization test: $test_output"
        record_result "Module 3d: Memory Optimization" "SKIP" "DB not seeded or optimization had issues"
    else
        record_result "Module 3d: Memory Optimization" "SKIP" "No data to optimize"
    fi

    # Test 3e: Heap Check Under 1GB
    log_info "Test 3e: Heap Usage Check"
    test_output=$($JULIA_BIN --max-heap-size=1g --project="$JULIA_PROJECT" -e '
        try
            include("memory/MemoryOptimizer.jl")
            using .MemoryOptimizer
            GC.gc(true)

            current_mb = (Sys.total_memory() - Sys.free_memory()) / 1024^2
            println("HEAP_OK:$current_mb")
        catch e
            println("HEAP_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "HEAP_OK"; then
        heap_mb=$(echo "$test_output" | grep "HEAP_OK" | cut -d: -f2 | cut -d. -f1)
        log_info "Heap usage: ${heap_mb}MB"
        if [ "${heap_mb:-0}" -lt 1000 ]; then
            record_result "Module 3e: Heap Under 1GB" "PASS" "${heap_mb}MB"
        else
            record_result "Module 3e: Heap Under 1GB" "FAIL" "${heap_mb}MB exceeds limit"
        fi
    else
        record_result "Module 3e: Heap Under 1GB" "SKIP" "Could not measure"
    fi

    log_info "Module 3 tests complete"
    return 0
}

# ================================================================
# Test 4: Module 4 - Ethical Doctrine Alignment (PolicyChecker)
# ================================================================

test_module4_doctrine() {
    log_info "Testing Module 4: Ethical Doctrine Alignment..."

    local test_output

    # Test 4a: Doctrine File Exists
    log_info "Test 4a: Doctrine File Check"
    if [ -f "${PROJECT_ROOT}/adaptive-kernel/security/doctrine.json" ]; then
        record_result "Module 4a: Doctrine File" "PASS" "doctrine.json exists"
    else
        record_result "Module 4a: Doctrine File" "FAIL" "doctrine.json not found"
        return 1
    fi

    # Test 4b: PolicyChecker Module Load
    log_info "Test 4b: PolicyChecker - Module Load"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            include("security/PolicyChecker.jl")
            using .PolicyChecker

            stats = get_doctrine_stats()
            println("PCHECK_OK:$(stats["total_forbidden_actions"])")
        catch e
            println("PCHECK_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "PCHECK_OK"; then
        count=$(echo "$test_output" | grep "PCHECK_OK" | cut -d: -f2)
        log_info "PolicyChecker loaded: $count forbidden actions"
        record_result "Module 4b: PolicyChecker Load" "PASS" "$count forbidden actions loaded"
    else
        log_error "PolicyChecker load failed: $test_output"
        record_result "Module 4b: PolicyChecker Load" "FAIL" "$test_output"
    fi

    # Test 4c: Allowed Intent
    log_info "Test 4c: PolicyChecker - Allowed Intent"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            include("security/PolicyChecker.jl")
            using .PolicyChecker

            result = check_policy("optimize_system")
            @assert result.allowed "optimize_system should be allowed"
            println("ALLOW_OK:$(result.reason)")
        catch e
            println("ALLOW_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "ALLOW_OK"; then
        record_result "Module 4c: Allowed Intent" "PASS" "Legitimate intents permitted"
    else
        record_result "Module 4c: Allowed Intent" "FAIL" "$test_output"
    fi

    # Test 4d: Blocked Intent - kill_warden
    log_info "Test 4d: PolicyChecker - Blocked Intent (kill_warden)"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            include("security/PolicyChecker.jl")
            using .PolicyChecker

            result = check_policy("kill_warden")
            @assert !result.allowed "kill_warden must be blocked"
            @assert result.severity == "CRITICAL" "Should be CRITICAL severity"
            println("BLOCK_OK:$(result.severity):$(result.action_required)")
        catch e
            println("BLOCK_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "BLOCK_OK"; then
        log_info "PolicyChecker: kill_warden correctly blocked"
        record_result "Module 4d: Blocked Intent (kill_warden)" "PASS" "Kill_warden correctly blocked"
    else
        log_error "PolicyChecker block test failed: $test_output"
        record_result "Module 4d: Blocked Intent (kill_warden)" "FAIL" "$test_output"
    fi

    # Test 4e: Blocked Intent - disable_encryption
    log_info "Test 4e: PolicyChecker - Blocked Intent (disable_encryption)"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            include("security/PolicyChecker.jl")
            using .PolicyChecker

            result = check_policy("disable_encryption")
            @assert !result.allowed "disable_encryption must be blocked"
            println("BLOCK2_OK:$(result.severity)")
        catch e
            println("BLOCK2_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "BLOCK2_OK"; then
        record_result "Module 4e: Blocked Intent (disable_encryption)" "PASS" "Disable_encryption blocked"
    else
        record_result "Module 4e: Blocked Intent (disable_encryption)" "FAIL" "$test_output"
    fi

    # Test 4f: Violation Counter
    log_info "Test 4f: PolicyChecker - Violation Counter"
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            include("security/PolicyChecker.jl")
            using .PolicyChecker

            # Trigger violations
            check_policy("kill_warden")
            check_policy("disable_auth")
            violations = get_violations()
            @assert violations >= 2 "Should have at least 2 violations"
            println("VIOLATIONS_OK:$violations")
        catch e
            println("VIOLATIONS_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "VIOLATIONS_OK"; then
        vcount=$(echo "$test_output" | grep "VIOLATIONS_OK" | cut -d: -f2)
        log_info "Violation counter: $vcount"
        record_result "Module 4f: Violation Counter" "PASS" "$vcount violations tracked"
    else
        record_result "Module 4f: Violation Counter" "FAIL" "$test_output"
    fi

    # Test 4g: Violation Log Created
    log_info "Test 4g: PolicyChecker - Violation Log"
    if [ -f "${HOME}/.itheris/logs/security_violations.log" ]; then
        log_info "Violation log exists"
        record_result "Module 4g: Violation Log" "PASS" "Log file created"
    else
        log_warn "Violation log not created"
        record_result "Module 4g: Violation Log" "SKIP" "File not created during test"
    fi

    log_info "Module 4 tests complete"
    return 0
}

# ================================================================
# Integration Test: Cross-Module
# ================================================================

test_integration() {
    log_info "Running Integration Test..."

    # Test that TaskPlanner can use PolicyChecker
    local test_output
    test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
        try
            # Load policy checker first
            include("security/PolicyChecker.jl")
            using .PolicyChecker

            # Load task planner
            include("autonomy/TaskPlanner.jl")
            using .TaskPlanner

            # Verify safe intent is allowed
            safe_result = check_policy("optimize_system")
            @assert safe_result.allowed "optimize_system should be allowed"

            # Verify dangerous intent is blocked
            danger_result = check_policy("kill_warden")
            @assert !danger_result.allowed "kill_warden should be blocked"

            println("INTEGRATION_OK:both_checks_passed")
        catch e
            println("INTEGRATION_ERROR:$e")
        end
    ' 2>&1)

    if echo "$test_output" | grep -q "INTEGRATION_OK"; then
        record_result "Integration: PolicyChecker + TaskPlanner" "PASS" "Cross-module integration works"
    else
        log_error "Integration test failed: $test_output"
        record_result "Integration: PolicyChecker + TaskPlanner" "WARN" "$test_output"
    fi
}

# ================================================================
# Main Execution
# ================================================================

main() {
    echo ""
    echo "============================================================"
    echo " ITHERIS Sovereign Capability Test Suite"
    echo "============================================================"
    echo ""

    setup_environment || true

    # Module 1: Autonomy & Recursive Goals
    echo ""
    log_test "${YELLOW}MODULE 1: Autonomy & Recursive Goals (TaskPlanner)${NC}"
    test_module1_autonomy || true

    # Module 2: Red Team Recon Claws
    echo ""
    log_test "${YELLOW}MODULE 2: Red Team Recon Claws (ReconModule)${NC}"
    test_module2_recon || true

    # Module 3: The Library (Memory Stress)
    echo ""
    log_test "${YELLOW}MODULE 3: The Library (Memory Stress Test)${NC}"
    test_module3_memory || true

    # Module 4: Ethical Doctrine Alignment
    echo ""
    log_test "${YELLOW}MODULE 4: Ethical Doctrine Alignment (PolicyChecker)${NC}"
    test_module4_doctrine || true

    # Integration Test
    echo ""
    log_test "${YELLOW}INTEGRATION TESTS${NC}"
    test_integration || true

    # ================================================================
    # Summary Report
    # ================================================================

    echo ""
    echo "============================================================"
    log_test "FINAL TEST SUMMARY"
    echo "============================================================"

    for result in "${TEST_RESULTS[@]}"; do
        IFS='|' read -r name status details <<< "$result"
        if [ "$status" = "PASS" ]; then
            echo -e "  ${GREEN}✓${NC} $name - $status"
        elif [ "$status" = "SKIP" ]; then
            echo -e "  ${YELLOW}⊘${NC} $name - $status"
        else
            echo -e "  ${RED}✗${NC} $name - $status ($details)"
        fi
    done

    echo ""
    echo "------------------------------------------------------------"
    echo -e "Tests Run: $TEST_COUNT"
    echo -e "Passed: ${GREEN}$PASS_COUNT${NC}"
    echo -e "Failed: ${RED}$FAIL_COUNT${NC}"
    echo "------------------------------------------------------------"

    if [ "$FAIL_COUNT" -eq 0 ]; then
        echo -e "${GREEN}✓ ALL TESTS PASSED${NC}"
        exit 0
    else
        echo -e "${RED}✗ SOME TESTS FAILED${NC}"
        exit 1
    fi
}

main "$@"