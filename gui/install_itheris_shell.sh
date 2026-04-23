#!/bin/bash
# =============================================================================
# ITHERIS SOVEREIGN - Desktop Shell Installation Script
# =============================================================================
# Installs the Itheris Desktop Shell to /opt/itheris/
# Run with: sudo bash install_itheris_shell.sh
#
# This script:
#   1. Creates /opt/itheris directory structure
#   2. Copies the GUI application
#   3. Creates .desktop entry for Lubuntu
#   4. Sets up required dependencies
# =============================================================================

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

echo -e "${CYAN}╔══════════════════════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}║         ITHERIS SOVEREIGN - Desktop Shell Installer           ║${NC}"
echo -e "${CYAN}╚══════════════════════════════════════════════════════════════╝${NC}"
echo ""

# Check if running as root
if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}ERROR: Please run as root (sudo)${NC}"
    echo "Usage: sudo bash install_itheris_shell.sh"
    exit 1
fi

# Get script directory (wherever it's run from)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="/opt/itheris"

echo -e "${YELLOW}[1/5] Creating directory structure...${NC}"
mkdir -p "$INSTALL_DIR/assets"
mkdir -p "$INSTALL_DIR/logs"
chmod 755 "$INSTALL_DIR"
chmod 755 "$INSTALL_DIR/assets"
chmod 755 "$INSTALL_DIR/logs"
echo -e "${GREEN}✓${NC} Created $INSTALL_DIR"

echo -e "${YELLOW}[2/5] Copying GUI application...${NC}"
cp "$SCRIPT_DIR/itheris_gui.py" "$INSTALL_DIR/"
chmod +x "$INSTALL_DIR/itheris_gui.py"
echo -e "${GREEN}✓${NC} Copied itheris_gui.py"

# Create empty events.log if it doesn't exist
if [ ! -f "$INSTALL_DIR/events.log" ]; then
    touch "$INSTALL_DIR/events.log"
    chmod 666 "$INSTALL_DIR/events.log"
    echo -e "${GREEN}✓${NC} Created events.log"
fi

echo -e "${YELLOW}[3/5] Checking Python dependencies...${NC}"

# Check for Python 3
if ! command -v python3 &> /dev/null; then
    echo -e "${RED}ERROR: Python 3 not found${NC}"
    exit 1
fi

PYTHON_VERSION=$(python3 --version | cut -d' ' -f2 | cut -d'.' -f1-2)
echo -e "${CYAN}  Found Python $PYTHON_VERSION${NC}"

# Check if pip is available, install if missing
if ! command -v pip3 &> /dev/null && ! python3 -m pip --version &> /dev/null; then
    echo -e "${YELLOW}  pip not found, installing python3-pip...${NC}"
    apt-get update -qq && apt-get install -y -qq python3-pip
fi

# Check and install required packages
MISSING_PACKAGES=()

if ! python3 -c "import customtkinter" 2>/dev/null; then
    MISSING_PACKAGES+=("customtkinter")
fi

if ! python3 -c "import zmq" 2>/dev/null; then
    MISSING_PACKAGES+=("pyzmq")
fi

if [ ${#MISSING_PACKAGES[@]} -gt 0 ]; then
    echo -e "${YELLOW}  Installing: ${MISSING_PACKAGES[*]}${NC}"
    pip3 install --break-system-packages "${MISSING_PACKAGES[@]}" || \
    pip3 install "${MISSING_PACKAGES[@]}"
    echo -e "${GREEN}✓${NC} Dependencies installed"
else
    echo -e "${GREEN}✓${NC} Dependencies already installed"
fi

echo -e "${YELLOW}[4/5] Creating .desktop entry...${NC}"

# Create .local/share/applications if it doesn't exist
mkdir -p "$HOME/.local/share/applications"

# Create the .desktop file
cat > "$HOME/.local/share/applications/itheris.desktop" << 'EOF'
[Desktop Entry]
Type=Application
Name=Itheris Sovereign
Comment=Sovereign AI Assistant - Brain & Warden Interface
Exec=python3 /opt/itheris/itheris_gui.py
Icon=/opt/itheris/assets/icon.png
Terminal=false
Categories=Development;Science;ArtificialIntelligence;
Keywords=AI;assistant;neural;brain;security;warden;
StartupNotify=true
X-GNOME-Autostart-enabled=false
EOF

chmod 644 "$HOME/.local/share/applications/itheris.desktop"
echo -e "${GREEN}✓${NC} Created .desktop entry"

# Try to create icon (if ImageMagick is available)
if command -v convert &> /dev/null; then
    # Create a simple 64x64 icon with the Itheris logo
    convert -size 64x64 xc:'#0a0a0f' \
            -fill '#00f0ff' -draw "circle 32,32 32,8" \
            -fill '#0a0a0f' -draw "circle 32,32 32,20" \
            "$INSTALL_DIR/assets/icon.png" 2>/dev/null || true
    echo -e "${GREEN}✓${NC} Created icon (ImageMagick)"
elif command -v python3 &> /dev/null; then
    # Create icon using Python
    python3 << 'PYEOF'
import os
try:
    from PIL import Image, ImageDraw
    img = Image.new('RGBA', (64, 64), (10, 10, 15, 255))
    draw = ImageDraw.Draw(img)
    # Draw cyan circle
    draw.ellipse([8, 8, 56, 56], fill=(0, 240, 255, 255))
    # Draw inner dark circle
    draw.ellipse([20, 20, 44, 44], fill=(10, 10, 15, 255))
    img.save('/opt/itheris/assets/icon.png')
except ImportError:
    # PIL not available, create minimal placeholder
    with open('/opt/itheris/assets/icon.png', 'wb') as f:
        # Minimal 1x1 transparent PNG
        f.write(b'\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89\x00\x00\x00\nIDATx\x9cc\x00\x01\x00\x00\x05\x00\x01\r\n-\xb4\x00\x00\x00\x00IEND\xaeB`\x82')
PYEOF
    echo -e "${GREEN}✓${NC} Created icon (Python)"
else
    echo -e "${YELLOW}⚠${NC} Could not create icon - install ImageMagick or PIL"
fi

echo -e "${YELLOW}[5/5] Verifying installation...${NC}"

# Verify files exist
if [ -f "$INSTALL_DIR/itheris_gui.py" ]; then
    echo -e "${GREEN}✓${NC} GUI application installed"
else
    echo -e "${RED}✗${NC} GUI application missing!"
    exit 1
fi

if [ -f "$HOME/.local/share/applications/itheris.desktop" ]; then
    echo -e "${GREEN}✓${NC} Desktop entry installed"
else
    echo -e "${RED}✗${NC} Desktop entry missing!"
    exit 1
fi

echo ""
echo -e "${CYAN}╔══════════════════════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}║                    INSTALLATION COMPLETE                     ║${NC}"
echo -e "${CYAN}╚══════════════════════════════════════════════════════════════╝${NC}"
echo ""
echo -e "${GREEN}Itheris Sovereign Desktop Shell has been installed!${NC}"
echo ""
echo "To launch:"
echo "  • From menu: Search for 'Itheris' in your application menu"
echo "  • From terminal: python3 /opt/itheris/itheris_gui.py"
echo "  • From file manager: Double-click /opt/itheris/itheris_gui.py"
echo ""
echo "The GUI connects to the daemon via:"
echo "  • IPC: /dev/shm/itheris_ipc"
echo "  • Log: /opt/itheris/events.log"
echo ""
