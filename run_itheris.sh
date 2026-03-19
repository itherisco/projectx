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

# Step 1: Build the ITHERIS Daemon (Secure Nervous System)
echo "🦀 Building the Daemon..."
cd itheris-daemon && cargo build --release && cd ..

# Step 2: Ensure assets and legos exist
mkdir -p assets legos

# Step 3: Launch the Daemon
# The Daemon will manage the Julia runtime and provide gRPC/Socket interfaces
echo "🧠 Handing control to the ITHERIS Daemon..."
# Ensure julia uses the correct project path
export JULIA_PROJECT="./adaptive-kernel"
export RUST_LOG=info
./itheris-daemon/target/release/itheris-daemon
