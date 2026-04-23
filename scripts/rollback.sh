#!/bin/bash
# rollback.sh - Emergency Rollback Procedures for ITHERIS Production
#
# Usage:
#   ./scripts/rollback.sh                    # Interactive rollback
#   ./scripts/rollback.sh --auto --version=1.5.0  # Auto rollback to version
#   ./scripts/rollback.sh --emergency        # Emergency stop only
#
# Target: <5 minute rollback time

set -euo pipefail

# Configuration
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROLLBACK_LOG="${ROOT_DIR}/logs/rollback-$(date +%Y%m%d-%H%M%S).log"
BACKUP_DIR="${ROOT_DIR}/backups"
HEALTH_CHECK_URL="http://localhost:8080/health"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log() { echo -e "${BLUE}[ROLLBACK]${NC} $*" | tee -a "${ROLLBACK_LOG}"; }
success() { echo -e "${GREEN}✅${NC} $*" | tee -a "${ROLLBACK_LOG}"; }
warn() { echo -e "${YELLOW}⚠️${NC} $*" | tee -a "${ROLLBACK_LOG}"; }
error() { echo -e "${RED}❌${NC} $*" | tee -a "${ROLLBACK_LOG}"; }

mkdir -p "$(dirname "${ROLLBACK_LOG}")" "${BACKUP_DIR}"

# Parse arguments
AUTO_MODE=false
EMERGENCY_MODE=false
TARGET_VERSION=""

while [[ $# -gt 0 ]]; do
    case $1 in
        --auto) AUTO_MODE=true; shift ;;
        --emergency) EMERGENCY_MODE=true; shift ;;
        --version=*) TARGET_VERSION="${1#*=}"; shift ;;
        --version) TARGET_VERSION="$2"; shift 2 ;;
        *) error "Unknown option: $1"; exit 1 ;;
    esac
done

log "Starting rollback procedure (PID: $$)"
log "Mode: $([ "$EMERGENCY_MODE" = true ] && echo 'EMERGENCY' || echo 'STANDARD')"
log "Timestamp: $(date -Iseconds)"

# ============================================================================
# STEP 1: Stop All ITHERIS Processes
# ============================================================================
step1_stop_processes() {
    log "Step 1: Stopping all ITHERIS processes..."
    
    local processes=(
        "itheris-daemon"
        "itheris-tui"
        "julia.*CognitiveOrchestrator"
        "brain_sync"
        "heartbeat"
        "goal_engine"
    )
    
    for proc in "${processes[@]}"; do
        local pids=$(pgrep -f "$proc" 2>/dev/null || true)
        if [ -n "$pids" ]; then
            log "Stopping $proc (PIDs: $pids)..."
            echo "$pids" | xargs kill -TERM 2>/dev/null || true
            sleep 2
            # Force kill if still running
            echo "$pids" | xargs kill -KILL 2>/dev/null || true
        fi
    done
    
    # Stop systemd services if present
    if systemctl is-active --quiet itheris-daemon 2>/dev/null; then
        log "Stopping systemd service: itheris-daemon"
        sudo systemctl stop itheris-daemon || warn "Failed to stop systemd service"
    fi
    
    success "All processes stopped"
}

# ============================================================================
# STEP 2: Clean Up IPC Resources
# ============================================================================
step2_cleanup_ipc() {
    log "Step 2: Cleaning up IPC resources..."
    
    # Remove socket files
    local sockets=(
        "/tmp/itheris.sock"
        "/tmp/itheris_actions.sock"
        "/tmp/itheris_bridge.sock"
        "/var/run/itheris/*.sock"
        "${ROOT_DIR}/run/*.sock"
    )
    
    for socket in "${sockets[@]}"; do
        if [ -S "$socket" ]; then
            log "Removing socket: $socket"
            rm -f "$socket" || warn "Failed to remove $socket"
        fi
    done
    
    # Clean up shared memory segments
    local shm_segments=$(ipcs -m 2>/dev/null | grep "$(whoami)" | awk '{print $2}' || true)
    if [ -n "$shm_segments" ]; then
        log "Cleaning up shared memory segments..."
        echo "$shm_segments" | xargs -I {} ipcrm -m {} 2>/dev/null || true
    fi
    
    # Clean up message queues
    local msg_queues=$(ipcs -q 2>/dev/null | grep "$(whoami)" | awk '{print $2}' || true)
    if [ -n "$msg_queues" ]; then
        log "Cleaning up message queues..."
        echo "$msg_queues" | xargs -I {} ipcrm -q {} 2>/dev/null || true
    fi
    
    success "IPC resources cleaned"
}

# ============================================================================
# STEP 3: Backup Current State (if not emergency)
# ============================================================================
step3_backup_state() {
    if [ "$EMERGENCY_MODE" = true ]; then
        log "Step 3: Skipping backup (emergency mode)"
        return 0
    fi
    
    log "Step 3: Backing up current state..."
    
    local backup_name="pre-rollback-$(date +%Y%m%d-%H%M%S)"
    local backup_path="${BACKUP_DIR}/${backup_name}.tar.gz"
    
    # Backup configuration
    tar -czf "${backup_path}" \
        -C "${ROOT_DIR}" \
        config/ \
        logs/ \
        persistence/ \
        2>/dev/null || warn "Partial backup failure"
    
    log "State backed up to: ${backup_path}"
    success "Backup completed"
}

# ============================================================================
# STEP 4: Restore Previous Version (if specified)
# ============================================================================
step4_restore_version() {
    if [ -z "$TARGET_VERSION" ]; then
        log "Step 4: No target version specified, skipping restore"
        return 0
    fi
    
    log "Step 4: Restoring version ${TARGET_VERSION}..."
    
    # Check if version exists in git
    if git -C "${ROOT_DIR}" rev-parse "v${TARGET_VERSION}" >/dev/null 2>&1; then
        log "Found version tag v${TARGET_VERSION}"
        
        # Stash any local changes
        git -C "${ROOT_DIR}" stash push -m "auto-stash-before-rollback" || true
        
        # Checkout target version
        git -C "${ROOT_DIR}" checkout "v${TARGET_VERSION}" || {
            error "Failed to checkout version v${TARGET_VERSION}"
            return 1
        }
        
        # Rebuild if needed
        if [ -f "${ROOT_DIR}/Cargo.toml" ]; then
            log "Rebuilding Rust components..."
            (cd "${ROOT_DIR}/itheris-daemon" && cargo build --release) || warn "Rust build may have issues"
        fi
        
        success "Restored to version ${TARGET_VERSION}"
    else
        error "Version v${TARGET_VERSION} not found in git history"
        return 1
    fi
}

# ============================================================================
# STEP 5: Verify Rollback Completion
# ============================================================================
step5_verify() {
    log "Step 5: Verifying rollback completion..."
    
    local checks_passed=0
    local checks_total=3
    
    # Check 1: No processes running
    local running_procs=$(pgrep -f "itheris" 2>/dev/null | wc -l)
    if [ "$running_procs" -eq 0 ]; then
        success "No ITHERIS processes running"
        ((checks_passed++))
    else
        warn "$running_procs ITHERIS processes still running"
    fi
    
    # Check 2: No socket files
    local socket_count=0
    for socket in "/tmp/itheris.sock" "/tmp/itheris_actions.sock"; do
        [ -S "$socket" ] && ((socket_count++))
    done
    
    if [ "$socket_count" -eq 0 ]; then
        success "All IPC sockets cleaned"
        ((checks_passed++))
    else
        warn "$socket_count socket files still exist"
    fi
    
    # Check 3: HTTP endpoint down
    if ! curl -sf "${HEALTH_CHECK_URL}" >/dev/null 2>&1; then
        success "HTTP endpoint confirmed offline"
        ((checks_passed++))
    else
        warn "HTTP endpoint still responding"
    fi
    
    log "Verification: ${checks_passed}/${checks_total} checks passed"
    
    if [ "$checks_passed" -eq "$checks_total" ]; then
        success "Rollback verified successfully"
        return 0
    else
        warn "Rollback partially complete - manual review recommended"
        return 1
    fi
}

# ============================================================================
# STEP 6: Restart Services (if not emergency)
# ============================================================================
step6_restart() {
    if [ "$EMERGENCY_MODE" = true ]; then
        log "Step 6: Emergency mode - services remain stopped"
        log "To restart, run: ./run_itheris.sh"
        return 0
    fi
    
    if [ "$AUTO_MODE" = true ]; then
        log "Step 6: Auto-restarting services..."
        
        # Start canonical startup script
        if [ -f "${ROOT_DIR}/run_itheris.sh" ]; then
            "${ROOT_DIR}/run_itheris.sh" --no-tui &
            local start_pid=$!
            
            # Wait for startup
            sleep 5
            
            # Verify health
            if curl -sf "${HEALTH_CHECK_URL}" >/dev/null 2>&1; then
                success "Services restarted successfully"
            else
                warn "Services may not have started correctly - check logs"
            fi
        else
            error "run_itheris.sh not found - cannot auto-restart"
        fi
    else
        log "Step 6: Manual restart required"
        log "Run './run_itheris.sh' to restart the system"
    fi
}

# ============================================================================
# MAIN EXECUTION
# ============================================================================
main() {
    local start_time=$(date +%s)
    
    log "=========================================="
    log "ITHERIS Rollback Procedure"
    log "=========================================="
    
    # Confirmation (unless auto mode)
    if [ "$AUTO_MODE" = false ] && [ "$EMERGENCY_MODE" = false ]; then
        echo
        warn "This will stop all ITHERIS processes and clean up resources"
        read -p "Continue? (yes/no): " confirm
        if [ "$confirm" != "yes" ]; then
            log "Rollback cancelled by user"
            exit 0
        fi
    fi
    
    # Execute steps
    step1_stop_processes
    step2_cleanup_ipc
    step3_backup_state
    step4_restore_version || true  # Continue even if restore fails
    step5_verify || true  # Continue even if verification has warnings
    step6_restart
    
    local end_time=$(date +%s)
    local duration=$((end_time - start_time))
    
    log "=========================================="
    log "Rollback completed in ${duration} seconds"
    log "Log saved to: ${ROLLBACK_LOG}"
    log "=========================================="
    
    if [ "$duration" -lt 300 ]; then
        success "Rollback completed within target (<5 minutes)"
    else
        warn "Rollback took ${duration}s (target: <300s)"
    fi
}

# Run main
trap 'error "Rollback interrupted"; exit 130' INT TERM
main
exit 0
