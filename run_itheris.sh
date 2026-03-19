#!/bin/bash

# run_itheris.sh - The Sovereign Architecture Launcher

# Exit on error
set -e

echo "🚀 Launching ITHERIS Sovereign Intelligence (Level 5 Architecture)..."

# Ensure dependencies are available
if ! command -v cargo &> /dev/null; then
    echo "❌ Error: cargo is not installed."
    exit 1
fi

if ! command -v julia &> /dev/null; then
    echo "❌ Error: julia is not installed."
    exit 1
fi

# Step 1: Build the Rust Warden (Nervous System)
echo "🦀 Building the Warden..."
cargo build --release

# Step 2: Ensure assets and legos exist
mkdir -p assets legos

# Step 3: Launch the Warden
# The Warden will automatically spawn the Julia Brain
echo "🧠 Handing control to the Warden..."
# Ensure julia uses the correct project path
export JULIA_PROJECT="./adaptive-kernel"
./target/release/itheris-warden
