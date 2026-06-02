#!/bin/bash
# ITHERIS Optimized Startup Script
# Runs both daemon and Julia brain with performance tuning

set -e

echo "==================================="
echo "ITHERIS Performance-Optimized Start"
echo "==================================="

# Configuration
export ITHERIS_RUNTIME_DIR="${ITHERIS_RUNTIME_DIR:-/tmp/itheris_run}"
export ITHERIS_SOCKET_PATH="${ITHERIS_SOCKET_PATH:-$ITHERIS_RUNTIME_DIR/itheris.sock}"
export ITHERIS_LOG_LEVEL="${ITHERIS_LOG_LEVEL:-info}"

# Performance tuning
export ITHERIS_KERNEL_THRESHOLD="${ITHERIS_KERNEL_THRESHOLD:-0.6}"
export ITHERIS_TOKEN_EXPIRY_MINUTES="${ITHERIS_TOKEN_EXPIRY_MINUTES:-5}"
export JULIA_NUM_THREADS="${JULIA_NUM_THREADS:-auto}"

# Create runtime directory
mkdir -p "$ITHERIS_RUNTIME_DIR"

# Load .env file if it exists
if [ -f ".env" ]; then
    set -a  # automatically export all variables
    source .env
    set +a
    echo "✓ Loaded environment from .env"
fi

# Generate secrets if not set (for development)
# In production, these should be pre-configured
if [ -z "${JARVIS_KERNEL_SECRET:-}" ]; then
    echo "⚠ WARNING: JARVIS_KERNEL_SECRET not set"
    echo "⚠ Generating ephemeral secret for this session"
    echo "⚠ For production, run 'bash scripts/setup_api_keys.sh' and persist the .env file"
    export JARVIS_KERNEL_SECRET=$(openssl rand -hex 32)
fi

if [ -z "${JARVIS_EVENT_LOG_KEY:-}" ]; then
    echo "⚠ WARNING: JARVIS_EVENT_LOG_KEY not set"
    echo "⚠ Generating ephemeral key for this session"
    echo "⚠ For production, set JARVIS_EVENT_LOG_KEY in .env (32-byte base64)"
    export JARVIS_EVENT_LOG_KEY=$(openssl rand -base64 32 2>/dev/null || echo "fallback_$(date +%s)_$$")
fi

if [ -z "${JARVIS_FLOW_INTEGRITY_SECRET:-}" ]; then
    echo "⚠ WARNING: JARVIS_FLOW_INTEGRITY_SECRET not set"
    echo "⚠ Generating ephemeral secret for this session"
    echo "⚠ For production, run 'bash scripts/setup_api_keys.sh' and persist the .env file"
    export JARVIS_FLOW_INTEGRITY_SECRET=$(openssl rand -hex 32)
fi

echo ""
echo "Configuration:"
echo "  Runtime dir: $ITHERIS_RUNTIME_DIR"
echo "  Socket: $ITHERIS_SOCKET_PATH"
echo "  Kernel threshold: $ITHERIS_KERNEL_THRESHOLD"
echo "  Token expiry: $ITHERIS_TOKEN_EXPIRY_MINUTES min"
echo "  Julia threads: $JULIA_NUM_THREADS"
echo ""

# Check if daemon is built
if [ ! -f "itheris-daemon/target/release/itheris-daemon" ]; then
    echo "🔨 Building optimized Rust daemon..."
    cd itheris-daemon
    cargo build --release
    cd ..
fi

# Start Rust daemon
echo "🚀 Starting Itheris Daemon (optimized)..."
./itheris-daemon/target/release/itheris-daemon &
DAEMON_PID=$!
echo "  Daemon PID: $DAEMON_PID"

# Wait for daemon to be ready
echo "⏳ Waiting for daemon to initialize..."
for i in {1..30}; do
    if curl -s http://localhost:8080/health > /dev/null 2>&1; then
        echo "  ✓ Daemon ready on port 8080"
        break
    fi
    sleep 1
done

# Start Julia brain
echo "🧠 Starting Julia Brain (optimized)..."
cd adaptive-kernel

# Check for precompiled system image
if [ -f "itheris-sys.so" ]; then
    echo "  Using precompiled system image for fast startup"
    julia --sysimage=itheris-sys.so --project=. --optimize=3 --threads=$JULIA_NUM_THREADS src/run.jl &
else
    echo "  Starting with standard compilation (run precompile.jl for faster startup)"
    julia --project=. --optimize=3 --threads=$JULIA_NUM_THREADS src/run.jl &
fi

JULIA_PID=$!
echo "  Julia PID: $JULIA_PID"
cd ..

echo ""
echo "==================================="
echo "✓ ITHERIS System Running"
echo "==================================="
echo "Health check: curl http://localhost:8080/health"
echo "Stats:        curl http://localhost:8080/stats"
echo ""
echo "Press Ctrl+C to stop both services"
echo ""

# Wait for interrupt
trap "echo ''; echo '🛑 Shutting down...'; kill $DAEMON_PID $JULIA_PID 2>/dev/null; wait; echo '✓ Stopped'; exit 0" INT
wait
