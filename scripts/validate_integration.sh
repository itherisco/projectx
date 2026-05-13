#!/bin/bash
# validate_integration.sh - Quick validation that modules load correctly

set -euo pipefail

PROJECT_ROOT="/workspaces/projectx"
LOG_DIR="${PROJECT_ROOT}/test_results"
mkdir -p "$LOG_DIR"

JULIA_BIN="${JULIA_BIN:-julia}"
JULIA_PROJECT="${PROJECT_ROOT}/adaptive-kernel"

echo "============================================================"
echo " ITHERIS Integration Validation"
echo "============================================================"
echo ""

# Check Julia availability
if ! command -v "$JULIA_BIN" &> /dev/null; then
    echo "ERROR: Julia not found"
    exit 1
fi

echo "Julia: $JULIA_BIN"
echo "Project: $JULIA_PROJECT"
echo ""

# Test 1: Adaptive Kernel Project Activation
echo "Test 1: Project activation..."
test_output=$($JULIA_BIN --project="$JULIA_PROJECT" -e '
    try
        using Pkg
        Pkg.activate("'"$JULIA_PROJECT"'")
        println("PROJECT_OK")
    catch e
        println("PROJECT_ERROR:$e")
    end
' 2>&1)

if echo "$test_output" | grep -q "PROJECT_OK"; then
    echo "✓ Project activated successfully"
else
    echo "✗ Project activation failed: $test_output"
fi

# Test 2: Basic Julia functionality
echo "Test 2: Basic Julia functionality..."
test_output=$($JULIA_BIN -e '
    println("JULIA_OK:$(VERSION)")
' 2>&1)

if echo "$test_output" | grep -q "JULIA_OK"; then
    julia_version=$(echo "$test_output" | grep "JULIA_OK" | cut -d: -f2)
    echo "✓ Julia version: $julia_version"
else
    echo "✗ Julia not working"
fi

# Test 3: SQLite availability
echo "Test 3: SQLite package..."
test_output=$($JULIA_BIN -e '
    try
        using SQLite
        println("SQLITE_OK")
    catch e
        println("SQLITE_ERROR:$e")
    end
' 2>&1)

if echo "$test_output" | grep -q "SQLITE_OK"; then
    echo "✓ SQLite available"
else
    echo "⚠ SQLite not available - may need to install"
fi

# Test 4: JSON package
echo "Test 4: JSON package..."
test_output=$($JULIA_BIN -e '
    try
        using JSON
        println("JSON_OK")
    catch e
        println("JSON_ERROR:$e")
    end
' 2>&1)

if echo "$test_output" | grep -q "JSON_OK"; then
    echo "✓ JSON available"
else
    echo "⚠ JSON not available"
fi

# Test 5: Test script exists and is executable
echo ""
echo "Test 5: Test script..."
if [ -f "${PROJECT_ROOT}/test_capabilities.sh" ]; then
    chmod +x "${PROJECT_ROOT}/test_capabilities.sh"
    echo "✓ test_capabilities.sh exists and is executable"
else
    echo "✗ test_capabilities.sh not found"
fi

# Test 6: Seed script
echo "Test 6: Seed script..."
if [ -f "${PROJECT_ROOT}/seed_hippocampus.py" ]; then
    chmod +x "${PROJECT_ROOT}/seed_hippocampus.py"
    echo "✓ seed_hippocampus.py exists"
else
    echo "✗ seed_hippocampus.py not found"
fi

# Test 7: Doctrine file
echo "Test 7: Doctrine file..."
if [ -f "${PROJECT_ROOT}/adaptive-kernel/security/doctrine.json" ]; then
    echo "✓ doctrine.json exists"
    # Validate JSON
    if python3 -c "import json; json.load(open('${PROJECT_ROOT}/adaptive-kernel/security/doctrine.json'))" 2>/dev/null; then
        echo "✓ doctrine.json is valid JSON"
    else
        echo "✗ doctrine.json is not valid JSON"
    fi
else
    echo "✗ doctrine.json not found"
fi

# Test 8: Key module files exist
echo ""
echo "Test 8: Module files..."
for module in "autonomy/TaskPlanner.jl" "autonomy/ReconModule.jl" "memory/MemoryOptimizer.jl" "security/PolicyChecker.jl"; do
    if [ -f "${PROJECT_ROOT}/adaptive-kernel/${module}" ]; then
        echo "✓ ${module}"
    else
        echo "✗ ${module} NOT FOUND"
    fi
done

# Test 9: Rust subprocess manager
echo ""
echo "Test 9: Rust modules..."
if [ -f "${PROJECT_ROOT}/itharis-daemon/src/capabilities/subprocess_manager.rs" ]; then
    echo "✓ subprocess_manager.rs exists"
else
    echo "✗ subprocess_manager.rs NOT FOUND"
fi

echo ""
echo "============================================================"
echo " Integration validation complete"
echo "============================================================"