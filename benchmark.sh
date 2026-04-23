#!/bin/bash
# ITHERIS Performance Benchmark Suite

set -e

echo "==================================="
echo "ITHERIS Performance Benchmark"
echo "==================================="

# Check if wrk is installed
if ! command -v wrk &> /dev/null; then
    echo "⚠️  wrk not found, installing..."
    sudo apt-get update -qq && sudo apt-get install -y -qq wrk 2>/dev/null || {
        echo "Could not install wrk automatically"
        echo "Install with: sudo apt-get install wrk"
        exit 1
    }
fi

# Configuration
DAEMON_URL="http://localhost:8080"
DURATION=30
THREADS=4
CONNECTIONS=100

echo ""
echo "Configuration:"
echo "  Target: $DAEMON_URL"
echo "  Duration: ${DURATION}s per test"
echo "  Threads: $THREADS"
echo "  Connections: $CONNECTIONS"
echo ""

# Test 1: Health endpoint latency
echo "Test 1: Health Endpoint Latency"
echo "--------------------------------"
wrk -t$THREADS -c$CONNECTIONS -d${DURATION}s --latency "$DAEMON_URL/health" 2>&1 | tee /tmp/benchmark_health.txt
echo ""

# Test 2: Stats endpoint (more data)
echo "Test 2: Stats Endpoint (JSON payload)"
echo "---------------------------------------"
wrk -t$THREADS -c$CONNECTIONS -d${DURATION}s --latency "$DAEMON_URL/stats" 2>&1 | tee /tmp/benchmark_stats.txt
echo ""

# Test 3: Capabilities endpoint
echo "Test 3: Capabilities Endpoint"
echo "-----------------------------"
wrk -t$THREADS -c$CONNECTIONS -d${DURATION}s --latency "$DAEMON_URL/api/capabilities" 2>&1 | tee /tmp/benchmark_capabilities.txt
echo ""

# Parse results
echo "==================================="
echo "Benchmark Summary"
echo "==================================="

for test in health stats capabilities; do
    file="/tmp/benchmark_${test}.txt"
    if [ -f "$file" ]; then
        rps=$(grep "Requests/sec:" "$file" | awk '{print $2}')
        latency=$(grep "Latency" "$file" | head -1 | awk '{print $2}')
        echo "  /$test: ${rps:-N/A} req/s, Latency: ${latency:-N/A}"
    fi
done

echo ""
echo "==================================="
echo "Detailed Results: /tmp/benchmark_*.txt"
echo "==================================="
