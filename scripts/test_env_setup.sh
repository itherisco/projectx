#!/bin/bash
# test_env_setup.sh - Setup environment variables for testing
#
# This script sources the .env file and sets required environment variables
# for running ITHERIS tests.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# Source the .env file if it exists (preferred for consistent secrets)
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

# Generate secure test secrets if not already set
# Using openssl for cryptographic randomness
if [ -z "${JARVIS_KERNEL_SECRET:-}" ]; then
    export JARVIS_KERNEL_SECRET=$(openssl rand -hex 32 2>/dev/null || echo "test-kernel-secret-$(date +%s)-$$")
    echo "Generated JARVIS_KERNEL_SECRET for testing"
fi

if [ -z "${JARVIS_FLOW_INTEGRITY_SECRET:-}" ]; then
    export JARVIS_FLOW_INTEGRITY_SECRET=$(openssl rand -hex 32 2>/dev/null || echo "test-flow-secret-$(date +%s)-$$")
    echo "Generated JARVIS_FLOW_INTEGRITY_SECRET for testing"
fi

# Set Julia environment
export JULIA_DEPOT_PATH="${JULIA_DEPOT_PATH:-/home/badra/.julia}"

echo "Test environment setup complete"
echo "JARVIS_KERNEL_SECRET: ${JARVIS_KERNEL_SECRET:0:16}..."
echo "JARVIS_FLOW_INTEGRITY_SECRET: ${JARVIS_FLOW_INTEGRITY_SECRET:0:16}..."
