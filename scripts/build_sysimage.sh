#!/bin/bash
# build_sysimage.sh - Build ITHERIS system image for fast Julia brain startup
# Usage: ./scripts/build_sysimage.sh [--force]

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
KERNEL_PATH="$PROJECT_ROOT/adaptive-kernel"
SYSIMAGE="$KERNEL_PATH/itheris_ultra.so"

FORCE=false
while [[ $# -gt 0 ]]; do
    case $1 in
        --force) FORCE=true; shift ;;
        *) shift ;;
    esac
done

# Check if already built (skip if exists and not forced)
if [ -f "$SYSIMAGE" ] && [ "$FORCE" = false ]; then
    echo "[Info] System image already exists: $SYSIMAGE"
    echo "[Info] Size: $(du -h "$SYSIMAGE" | cut -f1)"
    echo "[Info] Use --force to rebuild"
    exit 0
fi

echo "[Build] Compiling ITHERIS system image..."
echo "[Build] This will take several minutes"

cd "$KERNEL_PATH"

# Run the compiler
julia --project=. compile_brain.jl

# Verify
if [ -f "$SYSIMAGE" ]; then
    echo "[Success] System image ready: $SYSIMAGE"
    echo "[Info] Size: $(du -h "$SYSIMAGE" | cut -f1)"
    echo ""
    echo "The Rust daemon will automatically use this image on next startup."
else
    echo "[Error] System image build failed"
    exit 1
fi