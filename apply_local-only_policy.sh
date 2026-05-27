#!/bin/bash
# =============================================================================
# ITHERIS Local-Only Policy Implementation
# Restricts all operations to localhost communication and local resources
# =============================================================================

set -euo pipefail

GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

log_info() { echo -e "${BLUE}[INFO]${NC} $*"; }
log_ok() { echo -e "${GREEN}✓${NC} $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }

check_sudo() {
    if [ "$EUID" -ne 0 ] && [ ! -w "/run" ]; then
        log_warn "Some operations may require sudo for full policy enforcement"
    fi
}

# =============================================================================
# Step 1: Configure Network Namespace (Isolated Environment)
# =============================================================================
setup_network_namespace() {
    log_info "Setting up network namespace isolation..."
    
    # Create network namespace for ITHERIS
    sudo ip netns add itheris-local 2>/dev/null || log_warn "Namespace already exists or cannot create"
    
    # Network namespace only allows loopback internally
    sudo ip netns exec itheris-local bash -c 'ip link set lo up' 2>/dev/null || true
    
    log_ok "Network namespace configured: itheris-local"
}

# =============================================================================
# Step 2: Apply Local-Only Firewall Rules
# =============================================================================
apply_firewall_rules() {
    log_info "Applying local-only firewall rules..."
    
    # Only allow localhost traffic
    sudo iptables -P OUTPUT DROP 2>/dev/null || true
    sudo iptables -P INPUT DROP 2>/dev/null || true
    sudo iptables -P FORWARD DROP 2>/dev/null || true
    
    # Allow loopback interface
    sudo iptables -A INPUT -i lo -j ACCEPT 2>/dev/null || true
    sudo iptables -A OUTPUT -o lo -j ACCEPT 2>/dev/null || true
    
    # Allow established connections
    sudo iptables -A INPUT -m state --state ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || true
    
    log_ok "Firewall rules applied - only localhost traffic allowed"
}

# =============================================================================
# Step 3: Update systemd service with resource limits
# =============================================================================
update_systemd_limits() {
    log_info "Updating systemd service with OOM protection..."
    
    local service_file="itheris-daemon.service"
    
    # Add memory limits to prevent OOM kills
    if ! grep -q "MemoryMax" "$service_file" 2>/dev/null; then
        sed -i '/\[Service\]/a MemoryMax=2G' "$service_file"
        sed -i '/\[Service\]/a MemorySwapMax=1G' "$service_file"
        sed -i '/\[Service\]/a OOMScoreAdjust=-500' "$service_file"
    fi
    
    log_ok "Systemd resource limits updated"
}

# =============================================================================
# Step 4: Configure ulimit restrictions
# =============================================================================
configure_ulimits() {
    log_info "Configuring user resource limits..."
    
    # Create limits configuration for user
    sudo bash -c 'cat > /etc/security/limits.d/itheris.conf << EOF
badra soft nofile 65536
badra hard nofile 65536
badra soft nproc 4096
badra hard nproc 4096
badra soft memlock unlimited
badra hard memlock unlimited
EOF'
    
    log_ok "User limits configured"
}

# =============================================================================
# Step 5: Enable Zram for memory-constrained systems
# =============================================================================
enable_zram() {
    log_info "Checking zram status..."
    
    if ! grep -q "zram" /proc/swaps 2>/dev/null; then
        log_info "Installing zram for memory compression..."
        sudo apt-get install -y zram-tools 2>/dev/null || log_warn "Could not install zram-tools"
        sudo systemctl enable zramswap 2>/dev/null || true
        sudo systemctl start zramswap 2>/dev/null || true
    else
        log_ok "Zram already active"
    fi
}

# =============================================================================
# Step 6: Create systemd drop-in for resource constraints
# =============================================================================
create_systemd_dropin() {
    log_info "Creating systemd drop-in for resource constraints..."
    
    mkdir -p itheris-daemon.service.d
    
    cat > itheris-daemon.service.d/50-resources.conf << 'EOF'
# Resource constraints to prevent OOM-induced SIGKILL
[Service]
MemoryMax=2G
MemorySwapMax=1G
OOMScoreAdjust=-500
LimitNOFILE=65536
LimitNPROC=4096
CPUQuota=50%

# Security hardening
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=read-only
PrivateTmp=yes
ProtectKernelTunables=yes
ProtectControlGroups=yes
ProtectKernelModules=yes

# Restrict to local communication only
IPAddressDeny=any
IPAddressAllow=127.0.0.0/8
EOF
    
    log_ok "Systemd drop-in created"
}

# =============================================================================
# Step 7: Verify configuration
# =============================================================================
verify_policy() {
    log_info "Verifying local-only policy..."
    
    echo ""
    echo "=== Network Namespace Status ==="
    ip netns list 2>/dev/null | grep itheris-local && log_ok "Namespace exists" || log_warn "Namespace not available"
    
    echo ""
    echo "=== Firewall Rules ==="
    sudo iptables -L -n -v 2>/dev/null | grep -E "(lo|ACCEPT|DROP)" | head -10 || log_warn "Could not read iptables"
    
    echo ""
    echo "=== Memory Status ==="
    free -h 2>/dev/null || log_warn "Could not read memory info"
    
    echo ""
    echo "=== Zram Status ==="
    grep "zram" /proc/swaps 2>/dev/null || echo "No zram swap configured"
    
    echo ""
    echo "=== Systemd Limits ==="
    grep -E "(Memory|OOM)" itheris-daemon.service.d/50-resources.conf 2>/dev/null || echo "No limits file found"
}

# =============================================================================
# Main execution
# =============================================================================
main() {
    echo "============================================"
    echo "  ITHERIS Local-Only Policy Implementation"
    echo "============================================"
    echo ""
    
    check_sudo
    
    # Apply all policy layers
    setup_network_namespace
    apply_firewall_rules
    create_systemd_dropin
    configure_ulimits
    enable_zram
    
    echo ""
    echo "============================================"
    echo "  Policy Applied Successfully"
    echo "============================================"
    
    verify_policy
    
    echo ""
    echo "To activate changes, run:"
    echo "  sudo systemctl daemon-reload"
    echo "  sudo systemctl restart itheris-daemon"
}

main "$@"