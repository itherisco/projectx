#!/bin/bash
# ============================================================================
# setup_reasoning_gate.sh - Setup script for Itheris Reasoning Gate
# ============================================================================
#
# This script downloads a 4-bit quantized TinyLlama or Llama-3.2-1B GGUF model
# and starts the llama.cpp server for the Reasoning Gate.
#
# Memory requirements: ~600MB-800MB RAM (designed for i3 with 4GB RAM)
#
# Usage:
#   ./scripts/setup_reasoning_gate.sh
#
# ============================================================================

set -e

# Configuration
MODEL_DIR="${HOME}/.itheris/models"
LLAMA_SERVER_PORT=8081
LLAMA_SERVER_THREADS=2
LLAMA_SERVER_CONTEXT=2048

# Model options (choose one)
# Option 1: TinyLlama (1.1B parameters, ~667MB for Q4_K_M)
TINYLLAMA_URL="https://huggingface.co/TheBloke/TinyLlama-1.1B-Chat-v1.0-GGUF/resolve/main/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf"
TINYLLAMA_FILE="tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf"

# Option 2: Llama-3.2-1B (1.2B parameters, ~710MB for Q4_K_M)
LLAMA32_URL="https://huggingface.co/TheBloke/Llama-3.2-1B-Instruct-GGUF/resolve/main/llama-3.2-1b-instruct-q4_k_m.gguf"
LLAMA32_FILE="llama-3.2-1b-instruct-q4_k_m.gguf"

# Default model to use
MODEL_URL="${TINYLLAMA_URL}"
MODEL_FILE="${TINYLLAMA_FILE}"
MODEL_NAME="tiny-llama"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo -e "${GREEN}═══════════════════════════════════════════════════════════════${NC}"
echo -e "${GREEN}  Itheris Reasoning Gate Setup${NC}"
echo -e "${GREEN}  Tiny LLM for Resource-Constrained Environments${NC}"
echo -e "${GREEN}═══════════════════════════════════════════════════════════════${NC}"
echo ""

# Check if llama.cpp is installed
check_llama_cpp() {
    if command -v llama-server &> /dev/null; then
        echo -e "${GREEN}✓${NC} llama.cpp found at: $(which llama-server)"
        return 0
    elif [ -f "./llama-server" ]; then
        echo -e "${GREEN}✓${NC} llama.cpp found in current directory"
        return 0
    else
        echo -e "${RED}✗${NC} llama.cpp not found"
        return 1
    fi
}

# Create model directory
setup_model_dir() {
    echo -e "${YELLOW}→${NC} Creating model directory: ${MODEL_DIR}"
    mkdir -p "${MODEL_DIR}"
}

# Download the model
download_model() {
    local model_path="${MODEL_DIR}/${MODEL_FILE}"
    
    if [ -f "${model_path}" ]; then
        echo -e "${GREEN}✓${NC} Model already exists: ${MODEL_FILE}"
        return 0
    fi
    
    echo -e "${YELLOW}→${NC} Downloading ${MODEL_FILE}..."
    echo -e "${YELLOW}  URL:${NC} ${MODEL_URL}"
    echo -e "${YELLOW}  This may take a few minutes...${NC}"
    
    # Try wget first, then curl
    if command -v wget &> /dev/null; then
        wget -O "${model_path}" "${MODEL_URL}" || {
            echo -e "${RED}✗ Download failed with wget${NC}"
            return 1
        }
    elif command -v curl &> /dev/null; then
        curl -L -o "${model_path}" "${MODEL_URL}" || {
            echo -e "${RED}✗ Download failed with curl${NC}"
            return 1
        }
    else
        echo -e "${RED}✗ Neither wget nor curl available${NC}"
        return 1
    fi
    
    echo -e "${GREEN}✓${NC} Download complete!"
    return 0
}

# Start the llama.cpp server
start_llama_server() {
    local model_path="${MODEL_DIR}/${MODEL_FILE}"
    
    # Check if already running
    if curl -s http://localhost:${LLAMA_SERVER_PORT}/health &> /dev/null; then
        echo -e "${GREEN}✓${NC} llama.cpp server already running on port ${LLAMA_SERVER_PORT}"
        return 0
    fi
    
    echo -e "${YELLOW}→${NC} Starting llama.cpp server..."
    echo -e "${YELLOW}  Model:${NC} ${MODEL_FILE}"
    echo -e "${YELLOW}  Port:${NC} ${LLAMA_SERVER_PORT}"
    echo -e "${YELLOW}  Threads:${NC} ${LLAMA_SERVER_THREADS}"
    echo -e "${YELLOW}  Context:${NC} ${LLAMA_SERVER_CONTEXT}"
    echo ""
    echo -e "${YELLOW}  Memory usage: ~600MB-800MB (designed for i3 with 4GB RAM)${NC}"
    echo ""
    
    # Start in background
    nohup llama-server \
        -m "${model_path}" \
        --port ${LLAMA_SERVER_PORT} \
        --threads ${LLAMA_SERVER_THREADS} \
        -c ${LLAMA_SERVER_CONTEXT} \
        --log-disable \
        > /tmp/llama-server.log 2>&1 &
    
    # Wait for server to start
    echo -e "${YELLOW}→${NC} Waiting for server to start..."
    for i in {1..30}; do
        if curl -s http://localhost:${LLAMA_SERVER_PORT}/health &> /dev/null; then
            echo -e "${GREEN}✓${NC} Server started successfully!"
            return 0
        fi
        sleep 1
    done
    
    echo -e "${RED}✗ Server failed to start. Check /tmp/llama-server.log${NC}"
    return 1
}

# Test the server
test_server() {
    echo -e "${YELLOW}→${NC} Testing LLM server..."
    
    local response=$(curl -s -X POST "http://localhost:${LLAMA_SERVER_PORT}/v1/chat/completions" \
        -H "Content-Type: application/json" \
        -d '{
            "model": "'"${MODEL_NAME}"'",
            "messages": [{"role": "user", "content": "Hello"}],
            "max_tokens": 20
        }')
    
    if echo "${response}" | grep -q "content"; then
        echo -e "${GREEN}✓${NC} LLM server responding correctly!"
        return 0
    else
        echo -e "${RED}✗ Server test failed${NC}"
        echo "Response: ${response}"
        return 1
    fi
}

# Main execution
main() {
    echo ""
    
    # Check for llama.cpp
    if ! check_llama_cpp; then
        echo ""
        echo -e "${RED}Error: llama.cpp not found${NC}"
        echo ""
        echo "Please install llama.cpp first:"
        echo "  # On Ubuntu/Debian:"
        echo "  sudo apt install llama.cpp"
        echo ""
        echo "  # Or build from source:"
        echo "  git clone https://github.com/ggerganov/llama.cpp.git"
        echo "  cd llama.cpp"
        echo "  make"
        echo "  sudo cp llama-server /usr/local/bin/"
        echo ""
        exit 1
    fi
    
    # Setup
    setup_model_dir
    download_model
    
    # Start server
    start_llama_server
    
    # Test
    test_server
    
    echo ""
    echo -e "${GREEN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${GREEN}  Setup Complete!${NC}"
    echo -e "${GREEN}═══════════════════════════════════════════════════════════════${NC}"
    echo ""
    echo "The Reasoning Gate is now running on port ${LLAMA_SERVER_PORT}"
    echo ""
    echo "To use with Itheris:"
    echo "  1. The ReasoningGate.jl module will automatically connect"
    echo "  2. Start Itheris and run a reconnaissance scan"
    echo "  3. The Tiny Brain will decide next tactical moves"
    echo ""
    echo "To stop the server:"
    echo "  pkill llama-server"
    echo ""
    echo "To view logs:"
    echo "  tail -f /tmp/llama-server.log"
    echo ""
}

# Run main
main "$@"
