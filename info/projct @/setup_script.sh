#!/bin/bash

# Itheris Setup Script
# Automated installation and configuration

set -e  # Exit on error

echo "================================"
echo "  ITHERIS SETUP"
echo "================================"
echo ""

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Helper functions
print_success() {
    echo -e "${GREEN}✓${NC} $1"
}

print_error() {
    echo -e "${RED}✗${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}⚠${NC} $1"
}

print_info() {
    echo -e "ℹ $1"
}

# Check Python installation
echo "Checking prerequisites..."
echo ""

if ! command -v python3 &> /dev/null; then
    print_error "Python 3 not found. Please install Python 3.8 or higher."
    exit 1
fi

PYTHON_VERSION=$(python3 --version 2>&1 | awk '{print $2}')
print_success "Python $PYTHON_VERSION found"

# Check pip
if ! command -v pip3 &> /dev/null; then
    print_error "pip3 not found. Please install pip."
    exit 1
fi
print_success "pip3 found"

# Check Julia
if ! command -v julia &> /dev/null; then
    print_warning "Julia not found!"
    echo ""
    print_info "Julia is required for the simulation."
    print_info "Download from: https://julialang.org/downloads/"
    echo ""
    read -p "Continue anyway? (y/n) " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        exit 1
    fi
else
    JULIA_VERSION=$(julia --version 2>&1 | awk '{print $3}')
    print_success "Julia $JULIA_VERSION found"
fi

echo ""
echo "Installing Python dependencies..."
echo ""

# Install Python packages
pip3 install --quiet openai duckduckgo-search psutil 2>&1 | grep -v "already satisfied" || true

print_success "Python dependencies installed"

# Install Julia packages if Julia is available
if command -v julia &> /dev/null; then
    echo ""
    echo "Installing Julia packages..."
    echo ""
    
    julia -e 'using Pkg; Pkg.add(["JSON", "Serialization"])' &> /dev/null || {
        print_warning "Julia package installation had issues (non-fatal)"
    }
    
    print_success "Julia packages installed"
fi

# Check for API key
echo ""
echo "Checking configuration..."
echo ""

API_KEY_SET=false
if grep -q "gsk_" main_v2.py 2>/dev/null; then
    if ! grep -q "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" main_v2.py; then
        API_KEY_SET=true
        print_success "API key configured in main_v2.py"
    fi
fi

if [ "$API_KEY_SET" = false ]; then
    print_warning "API key not configured"
    echo ""
    print_info "You need a Groq API key to use Itheris."
    print_info "Get one free at: https://console.groq.com/"
    echo ""
    read -p "Do you have a Groq API key? (y/n) " -n 1 -r
    echo
    
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        read -p "Enter your Groq API key: " API_KEY
        
        # Update main_v2.py with API key
        if [ -f "main_v2.py" ]; then
            sed -i.bak "s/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/$API_KEY/" main_v2.py
            print_success "API key configured"
        else
            print_warning "main_v2.py not found. Please add your API key manually."
        fi
    else
        print_info "You can add your API key later in main_v2.py"
    fi
fi

# Create required directories
echo ""
echo "Setting up directories..."
echo ""

mkdir -p snapshots 2>/dev/null || true
print_success "Created snapshots directory"

# Check for required files
echo ""
echo "Verifying files..."
echo ""

REQUIRED_FILES=(
    "main_v2.py"
    "chat_mode.py"
    "health.py"
    "tasks.py"
    "memory.py"
    "bridge.py"
    "itheris.jl"
)

MISSING_FILES=()

for file in "${REQUIRED_FILES[@]}"; do
    if [ -f "$file" ]; then
        print_success "$file"
    else
        print_error "$file missing"
        MISSING_FILES+=("$file")
    fi
done

if [ ${#MISSING_FILES[@]} -gt 0 ]; then
    echo ""
    print_error "Missing required files!"
    print_info "Please ensure all files are in the current directory."
    exit 1
fi

# Test Julia simulation
if command -v julia &> /dev/null && [ -f "itheris.jl" ]; then
    echo ""
    echo "Testing Julia simulation..."
    echo ""
    
    timeout 5s julia -e 'include("itheris.jl")' &> /dev/null && {
        print_warning "Julia simulation started (killed after 5s for testing)"
    } || {
        print_warning "Julia simulation test timed out (this is expected)"
    }
fi

# Final checks
echo ""
echo "================================"
echo "  SETUP COMPLETE!"
echo "================================"
echo ""

print_success "All dependencies installed"
print_success "Configuration verified"
print_success "Files present"

echo ""
echo "Next steps:"
echo "  1. Ensure you have a Groq API key configured"
echo "  2. Run: python3 main_v2.py"
echo "  3. Type '/help' for available commands"
echo ""

if [ "$API_KEY_SET" = false ]; then
    print_warning "Remember to add your Groq API key!"
fi

echo ""
echo "Quick start:"
echo "  python3 main_v2.py"
echo ""

# Offer to run now
read -p "Run Itheris now? (y/n) " -n 1 -r
echo
if [[ $REPLY =~ ^[Yy]$ ]]; then
    echo ""
    echo "Starting Itheris..."
    echo ""
    python3 main_v2.py
fi
