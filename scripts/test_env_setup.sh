#!/bin/bash
# test_env_setup.sh - Setup environment variables for testing
#
# This script sources the .env file and sets required environment variables
# for running ITHERIS tests.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# Source the .env file if it exists
if [ -f "${PROJECT_ROOT}/.env" ]; then
    echo "Loading environment variables from .env"
    set -a
    source "${PROJECT_ROOT}/.env"
    set +a
fi

# Source the default environment variables
if [ -f "${SCRIPT_DIR}/itheris_env_defaults.sh" ]; then
    source "${SCRIPT_DIR}/itheris_env_defaults.sh"
fi

# Ensure required environment variables are set
export JARVIS_KERNEL_SECRET="${JARVIS_KERNEL_SECRET:-2ab141c3f7a9aabc70b2490c390519dc28b08439966d065f651bc907da9e6c25}"
export JARVIS_FLOW_INTEGRITY_SECRET="${JARVIS_FLOW_INTEGRITY_SECRET:-itheris_demo_key_1774970277}"

# Set Julia environment
export JULIA_DEPOT_PATH="${JULIA_DEPOT_PATH:-/home/badra/.julia}"

echo "Test environment setup complete"
echo "JARVIS_KERNEL_SECRET: ${JARVIS_KERNEL_SECRET:0:16}..."
echo "JARVIS_FLOW_INTEGRITY_SECRET: ${JARVIS_FLOW_INTEGRITY_SECRET:0:16}..."
