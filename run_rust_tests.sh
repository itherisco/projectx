#!/usr/bin/env bash
# run_rust_tests.sh - Run Rust FFI tests with proper serialization
#
# Usage: ./run_rust_tests.sh

set -e

echo " Running Rust FFI brick registry tests with --test-threads=1"
echo " This ensures test isolation and proper CString lifetime management"
echo ""

cd itheris-daemon
cargo test -- --test-threads=1 --nocapture 2>&1 | head -100

echo ""
echo " Rust FFI tests completed"