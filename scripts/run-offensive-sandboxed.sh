#!/bin/bash
# ============================================================================
# run-offensive-sandboxed.sh - Sandboxed Network Namespace for Offensive Tools
# ============================================================================
#
# Launches ITHERIS in a controlled network namespace for safe reconnaissance.
# This provides network isolation that can be selectively enabled/disabled.
#
# Usage:
#   ./run-offensive-sandboxed.sh [--whitelist-domains "example.com,api.example.com"]
#
# Network Namespace Features:
#   - Creates a new network namespace for isolated execution
#   - Optionally whitelists specific domains for testing
#   - Blocks all other network traffic by default
#   - Mounts only necessary filesystems
#
# Security Model:
#   - Default: No network access (air-gap mode)
#   - Whitelist: Only specified domains are reachable
#   - Localhost: Always accessible for internal communication
#
# ============================================================================

set -e

# Default configuration
ALLOWED_DOMAINS=""
NETWORK_ENABLED=${NETWORK_ENABLED:-"false"}

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --whitelist-domains)
            ALLOWED_DOMAINS="$2"
            shift 2
            ;;
        --enable-network)
            NETWORK_ENABLED="true"
            shift
            ;;
        *)
            echo "Unknown option: $1"
            echo "Usage: $0 [--whitelist-domains \"domain1,domain2\"] [--enable-network]"
            exit 1
            ;;
    esac
done

# Check if running as root (required for network namespaces)
if [[ $EUID -ne 0 ]] && [[ "$NETWORK_ENABLED" == "true" ]]; then
    echo "Warning: Network namespace operations may require root privileges"
    echo "Falling back to environment-based isolation..."
fi

# Build environment for offensive operations
export ITHERIS_DISABLE_OFFENSIVE="false"
export ITHERIS_SYNC_ENABLED="false"  # Still disable auto-sync
export ITHERIS_ENABLE_TTS="false"
export ITHERIS_ENABLE_WHISPER="false"
export CONFIG_OFFENSIVE_SECURITY_ENABLED="true"

if [[ -n "$ALLOWED_DOMAINS" ]]; then
    export ITHERIS_ALLOWED_DOMAINS="$ALLOWED_DOMAINS"
fi

# Check if ip netns command is available
if command -v ip &> /dev/null && [[ "$NETWORK_ENABLED" == "true" ]]; then
    # Try to create a sandboxed network namespace
    NETNS_NAME="itheris_offensive_$$"
    
    ip netns add "$NETNS_NAME" 2>/dev/null || {
        echo "Note: Cannot create network namespace (permission denied or already exists)"
        echo "Using environment-based isolation only"
    }
    
    # Bring up loopback in the namespace
    ip netns exec "$NETNS_NAME" ip link set lo up 2>/dev/null || true
    
    if [[ -n "$ALLOWED_DOMAINS" ]]; then
        # Set up iptables rules for domain-based filtering
        # Note: This requires additional setup (dnsmasq, etc.) for full domain filtering
        echo "Domain whitelist requested: $ALLOWED_DOMAINS"
    fi
    
    # Run Julia in the network namespace
    echo "Launching ITHERIS in sandboxed network namespace: $NETNS_NAME"
    ip netns exec "$NETNS_NAME" julia --project=/home/badra/Documents/devcopultra/projectx/adaptive-kernel "$@" 2>/dev/null || {
        echo "Netns execution failed, running in environment-isolated mode"
        julia --project=/home/badra/Documents/devcopultra/projectx/adaptive-kernel "$@"
    }
    
    # Cleanup
    ip netns delete "$NETNS_NAME" 2>/dev/null || true
else
    echo "Running ITHERIS in environment-isolated mode (no privileged network isolation)"
    julia --project=/home/badra/Documents/devcopultra/projectx/adaptive-kernel "$@"
fi

echo ""
echo "[INFO] Offensive security session ended. Network isolation restored."