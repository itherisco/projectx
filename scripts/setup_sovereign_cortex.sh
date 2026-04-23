#!/bin/bash
# =============================================================================
# Sovereign Cortex Setup Script
# =============================================================================
# This script prepares the environment for quantized GGUF model inference
# on the HP Pavilion g6 (i3, 4GB RAM)
#
# Usage: ./setup_sovereign_cortex.sh
# =============================================================================

set -e

echo "=============================================="
echo "Sovereign Cortex Setup for Itheris Warden"
echo "=============================================="

# Check if we have the required build dependencies
echo ""
echo "Checking build dependencies..."

MISSING_DEPS=()

# Check for pkg-config
if ! command -v pkg-config &> /dev/null; then
    MISSING_DEPS+=("pkg-config")
fi

# Check for libssl (openssl-dev)
if ! pkg-config --exists openssl 2>/dev/null; then
    # Check for libssl-dev directly
    if [ ! -f /usr/include/openssl/ssl.h ] && [ ! -f /usr/local/include/openssl/ssl.h ]; then
        MISSING_DEPS+=("libssl-dev")
    fi
fi

# Check for LLVM/Clang (required for llama_cpp bindings)
if ! command -v llvm-config &> /dev/null; then
    MISSING_DEPS+=("llvm-dev")
fi

if ! command -v clang &> /dev/null; then
    MISSING_DEPS+=("clang")
fi

if [ ${#MISSING_DEPS[@]} -gt 0 ]; then
    echo "⚠️  Missing build dependencies: ${MISSING_DEPS[*]}"
    echo ""
    echo "Please install the following packages:"
    echo "  sudo apt-get update"
    echo "  sudo apt-get install -y pkg-config libssl-dev llvm-dev clang"
    echo ""
    echo "After installation, rebuild with:"
    echo "  cargo build --features llama-cpp"
    echo ""
    echo "Continuing with base build (without Sovereign Cortex)..."
fi

# Create models directory
echo ""
echo "Setting up model directory..."
MODELS_DIR="/home/badra/models"
mkdir -p "$MODELS_DIR"

# Check if model already exists
MODEL_FILE="$MODELS_DIR/llama-3.2-1b-instruct-q4_k_m.gguf"
if [ -f "$MODEL_FILE" ]; then
    echo "✓ Model already exists: $MODEL_FILE"
else
    echo ""
    echo "📥 Model Setup"
    echo "------------"
    echo "To enable Sovereign Cortex, download a quantized GGUF model:"
    echo ""
    echo "Recommended: Llama-3.2-1B-Instruct-Q4_K_M.gguf (~800MB)"
    echo "  Source: https://huggingface.co/MaziyarPanahi/Llama-3.2-1B-Instruct-GGUF"
    echo ""
    echo "Alternative models (smaller):"
    echo "  - TinyLlama-1.1B-Chat-Q4_K_M.gguf (~700MB)"
    echo "    Source: https://huggingface.co/TheBloke/TinyLlama-1.1B-Chat-GGUF"
    echo ""
    echo "After downloading, place the model in: $MODELS_DIR/"
    echo "Then set: export ITHERIS_MODEL_PATH=$MODEL_FILE"
fi

# Create environment example
echo ""
echo "Creating environment configuration example..."
cat > /home/badra/projectx-main/.env.example << 'EOF'
# Sovereign Cortex Configuration
# Uncomment and adjust as needed:

# Path to GGUF model (default)
# ITHERIS_MODEL_PATH=/home/badra/models/llama-3.2-1b-instruct-q4_k_m.gguf

# Number of CPU threads for inference (default: auto-detect)
# ITHERIS_LLAMA_THREADS=2

# Max tokens for generation (default: 128)
# ITHERIS_MAX_TOKENS=128
EOF
echo "✓ Created .env.example"

# Summary
echo ""
echo "=============================================="
echo "Setup Complete!"
echo "=============================================="
echo ""
echo "To enable Sovereign Cortex:"
echo "  1. Install build deps: sudo apt install pkg-config libssl-dev llvm-dev clang"
echo "  2. Download a GGUF model to $MODELS_DIR/"
echo "  3. Rebuild: cargo build --features llama-cpp"
echo "  4. Run with: ITHERIS_MODEL_PATH=/path/to/model.gguf cargo run"
echo ""
echo "Base build (without LLM): cargo build"
echo "=============================================="