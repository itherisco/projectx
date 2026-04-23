#!/bin/bash
# ITHERIS Control Center Launcher
# Usage: ./launch_control_center.sh [options]

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Default settings
VENV_PATH="${SCRIPT_DIR}/venv"
USE_VENV=true
SKIP_DEPS=false
DAEMON_HOST="localhost"
CHAT_PORT="5555"
METRICS_PORT="5556"
HTTP_PORT="8080"

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --no-venv)
            USE_VENV=false
            shift
            ;;
        --venv-path)
            VENV_PATH="$2"
            shift 2
            ;;
        --skip-deps)
            SKIP_DEPS=true
            shift
            ;;
        --host)
            DAEMON_HOST="$2"
            shift 2
            ;;
        --chat-port)
            CHAT_PORT="$2"
            shift 2
            ;;
        --metrics-port)
            METRICS_PORT="$2"
            shift 2
            ;;
        --http-port)
            HTTP_PORT="$2"
            shift 2
            ;;
        --help|-h)
            echo "Usage: $0 [options]"
            echo ""
            echo "Options:"
            echo "  --no-venv          Don't use virtual environment"
            echo "  --venv-path PATH   Use custom venv path"
            echo "  --skip-deps        Skip dependency check"
            echo "  --host HOST        Daemon host (default: localhost)"
            echo "  --chat-port PORT   Chat ZMQ port (default: 5555)"
            echo "  --metrics-port PORT Metrics ZMQ port (default: 5556)"
            echo "  --http-port PORT   HTTP API port (default: 8080)"
            echo "  --help, -h         Show this help"
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            exit 1
            ;;
    esac
done

echo -e "${BLUE}╔════════════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║       ITHERIS Sovereign Control Center v3.0                ║${NC}"
echo -e "${BLUE}╚════════════════════════════════════════════════════════════╝${NC}"
echo ""

# Check if daemon is running
echo -e "${BLUE}[1/5] Checking ITHERIS daemon...${NC}"
if ! curl -s "http://${DAEMON_HOST}:${HTTP_PORT}/health" > /dev/null 2>&1; then
    echo -e "${YELLOW}⚠ ITHERIS daemon not detected at ${DAEMON_HOST}:${HTTP_PORT}${NC}"
    echo -e "${YELLOW}  The GUI will start but show disconnected status.${NC}"
    echo ""
else
    echo -e "${GREEN}✓ ITHERIS daemon is running${NC}"
fi

# Set up Python environment
echo -e "${BLUE}[2/5] Setting up Python environment...${NC}"
if [ "$USE_VENV" = true ]; then
    if [ ! -d "$VENV_PATH" ]; then
        echo -e "${YELLOW}Creating virtual environment at $VENV_PATH...${NC}"
        python3 -m venv "$VENV_PATH"
    fi
    source "$VENV_PATH/bin/activate"
    PYTHON="$VENV_PATH/bin/python3"
    echo -e "${GREEN}✓ Using virtual environment${NC}"
else
    PYTHON="python3"
    echo -e "${GREEN}✓ Using system Python${NC}"
fi

# Install/check dependencies
echo -e "${BLUE}[3/5] Checking dependencies...${NC}"
if [ "$SKIP_DEPS" = false ]; then
    if [ ! -f "${SCRIPT_DIR}/requirements.txt" ]; then
        echo -e "${RED}✗ requirements.txt not found${NC}"
        exit 1
    fi
    
    # Install required packages
    pip install -q -r "${SCRIPT_DIR}/requirements.txt" 2>&1 | grep -v "already satisfied" || true
    echo -e "${GREEN}✓ Dependencies installed${NC}"
else
    echo -e "${YELLOW}⚠ Skipping dependency check${NC}"
fi

# Check for optional dependencies
echo -e "${BLUE}[4/5] Checking optional features...${NC}"
OPTIONAL_DEPS=""

if python3 -c "import sounddevice" 2>/dev/null; then
    echo -e "${GREEN}  ✓ Wake word detection enabled${NC}"
else
    echo -e "${YELLOW}  ⚠ Wake word disabled (install sounddevice)${NC}"
    OPTIONAL_DEPS="sounddevice"
fi

if python3 -c "import psutil" 2>/dev/null; then
    echo -e "${GREEN}  ✓ Process monitoring enabled${NC}"
else
    echo -e "${YELLOW}  ⚠ Process monitoring disabled (install psutil)${NC}"
    OPTIONAL_DEPS="$OPTIONAL_DEPS psutil"
fi

# Set environment variables
export ITHERIS_CHAT_PORT="$CHAT_PORT"
export ITHERIS_METRICS_PORT="$METRICS_PORT"
export ITHERIS_HTTP_PORT="$HTTP_PORT"
export ITHERIS_HOST="$DAEMON_HOST"

echo ""
echo -e "${BLUE}[5/5] Starting Control Center...${NC}"
echo -e "${BLUE}════════════════════════════════════════════════════════════${NC}"
echo -e "${BLUE}  Host:      ${DAEMON_HOST}${NC}"
echo -e "${BLUE}  Chat Port: ${CHAT_PORT}${NC}"
echo -e "${BLUE}  Metrics:   ${METRICS_PORT}${NC}"
echo -e "${BLUE}  HTTP API:  ${HTTP_PORT}${NC}"
echo -e "${BLUE}════════════════════════════════════════════════════════════${NC}"
echo ""

# Launch the GUI
cd "$SCRIPT_DIR"
exec "$PYTHON" itheris_gui_expanded.py
