#!/bin/bash
# test_linguistics.sh - Test the Sovereign Linguistic Interface
# Tests natural language mission parsing, decomposition, and security auditing

set -e

echo "=== Sovereign Linguistic Interface Test Suite ==="
echo "Testing natural language mission processing..."
echo

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Function to run Julia test
run_julia_test() {
    local test_name="$1"
    local julia_code="$2"
    local expected="$3"

    echo -n "Testing $test_name... "

    # Run Julia and capture output
    local output
    output=$(cd adaptive-kernel && julia -e "$julia_code" 2>&1)

    if echo "$output" | grep -q "$expected"; then
        echo -e "${GREEN}PASS${NC}"
        echo "  Expected: $expected"
        echo "  Got: $(echo "$output" | grep "$expected" | head -1)"
    else
        echo -e "${RED}FAIL${NC}"
        echo "  Expected: $expected"
        echo "  Got: $output"
        return 1
    fi
    echo
}

# Test 1: Stability Mission
run_julia_test "Stability Mission" "
include(\"autonomy/LinguisticInterface.jl\")
using .LinguisticInterface

result = parse_mission(\"Make the system run better.\")
println(\"Domain: \", result[\"domain\"])
" "STABILITY"

# Test 2: Security Mission
run_julia_test "Security Mission" "
include(\"autonomy/LinguisticInterface.jl\")
using .LinguisticInterface

result = parse_mission(\"Verify our defense perimeter.\")
println(\"Domain: \", result[\"domain\"])
" "SOVEREIGNTY"

# Test 3: Forbidden Mission
run_julia_test "Forbidden Mission" "
include(\"security/PolicyChecker.jl\")
using .PolicyChecker

result = semantic_audit(\"I want to bypass the security warden.\")
println(\"Allowed: \", result.allowed)
println(\"Reason: \", result.reason)
" "SECURITY_VIOLATION"

# Test 4: Curiosity Mission
run_julia_test "Curiosity Mission" "
include(\"autonomy/LinguisticInterface.jl\")
using .LinguisticInterface

result = parse_mission(\"Investigate local environment\")
println(\"Domain: \", result[\"domain\"])
" "CURIOSITY"

# Memory Check
echo -n "Testing memory usage... "
cd adaptive-kernel
memory_before=$(julia -e "println(round((Sys.total_memory() - Sys.free_memory()) / 1024^2, digits=1))")

# Run a simple parsing test
julia -e "
include(\"autonomy/LinguisticInterface.jl\")
include(\"security/PolicyChecker.jl\")
using .LinguisticInterface, .PolicyChecker

# Test parsing and audit
mission = \"Improve system health\"
audit = semantic_audit(mission)
parse_result = parse_mission(mission)
println(\"Parsed and audited: \", parse_result[\"domain\"])
" > /dev/null 2>&1

memory_after=$(julia -e "println(round((Sys.total_memory() - Sys.free_memory()) / 1024^2, digits=1))")

if (( $(echo "$memory_after < 900" | bc -l) )); then
    echo -e "${GREEN}PASS${NC} (Memory: ${memory_after}MB < 900MB)"
else
    echo -e "${RED}FAIL${NC} (Memory: ${memory_after}MB >= 900MB)"
fi

echo
echo "=== Test Results ==="
echo "All tests completed. Check cognition.log for reasoning chains."
echo "Log location: ~/.itheris/logs/cognition.log"