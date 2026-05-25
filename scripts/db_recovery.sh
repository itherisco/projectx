#!/bin/bash
# db_recovery.sh - Database Recovery Script for ITHERIS SQLite Database
#
# Usage:
#   ./scripts/db_recovery.sh              # Run full recovery
#   ./scripts/db_recovery.sh --check-only # Only check integrity
#   ./scripts/db_recovery.sh --force-reset  # Force reset without backup
#
# Handles Error Code 100: Database corruption with WAL/SHM inconsistency

set -euo pipefail

# Configuration
DB_PATH="${HOME}/.itheris/data/itheris_memory.db"
BACKUP_DIR="${HOME}/.itheris/backups"
LOG_FILE="${HOME}/.itheris/logs/db_recovery-$(date +%Y%m%d-%H%M%S).log"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Parse arguments
CHECK_ONLY=false
FORCE_RESET=false

while [[ $# -gt 0 ]]; do
    case $1 in
        --check-only) CHECK_ONLY=true; shift ;;
        --force-reset) FORCE_RESET=true; shift ;;
        *) echo -e "${RED}Unknown option: $1${NC}"; exit 1 ;;
    esac
done

# Logging functions
log() { echo -e "${BLUE}[DB-RECOVERY]${NC} $*" | tee -a "${LOG_FILE}"; }
success() { echo -e "${GREEN}✓${NC} $*" | tee -a "${LOG_FILE}"; }
warn() { echo -e "${YELLOW}⚠${NC} $*" | tee -a "${LOG_FILE}"; }
error() { echo -e "${RED}✗${NC} $*" | tee -a "${LOG_FILE}"; }
info() { echo -e "${CYAN}[INFO]${NC} $*" | tee -a "${LOG_FILE}"; }

# Error Code 100 scenarios
# 100: Database file corrupted (disk I/O error or malformed)
# 101: WAL file corrupted or oversized
# 102: SHM corruption causing shared memory failures
ERROR_CODE_100=100
ERROR_CODE_101=101
ERROR_CODE_102=102

# Create directories
mkdir -p "$(dirname "${LOG_FILE}")" "${BACKUP_DIR}" 2>/dev/null || true

log "Starting database recovery procedure"
log "Database path: ${DB_PATH}"
log "Timestamp: $(date -Iseconds)"

# ============================================================================
# STEP 1: Check if database exists
# ============================================================================
step1_check_database() {
    log "Step 1: Checking database existence..."
    
    if [[ ! -f "${DB_PATH}" ]]; then
        if [[ -f "${DB_PATH}.wal" ]] || [[ -f "${DB_PATH}.shm" ]]; then
            warn "Database file missing but WAL/SHM files exist (Error Code 100 scenario)"
            # Attempt to recover from WAL
            if [[ "${FORCE_RESET}" == "true" ]]; then
                warn "Force reset: removing orphaned WAL/SHM files"
                rm -f "${DB_PATH}.wal" "${DB_PATH}.shm"
                return 0
            fi
            return ${ERROR_CODE_100}
        fi
        error "Database file does not exist: ${DB_PATH}"
        return 1
    fi
    
    success "Database file exists"
    info "Size: $(du -h "${DB_PATH}" | cut -f1)"
    return 0
}

# ============================================================================
# STEP 2: Backup current database
# ============================================================================
step2_backup_database() {
    log "Step 2: Creating backup..."
    
    local timestamp=$(date +%Y%m%d-%H%M%S)
    local backup_path="${BACKUP_DIR}/itheris_memory-${timestamp}.db"
    
    if cp "${DB_PATH}" "${backup_path}" 2>/dev/null; then
        success "Database backed up to: ${backup_path}"
        info "Backup size: $(du -h "${backup_path}" | cut -f1)"
    else
        warn "Database backup failed - proceeding without backup"
    fi
    
    # Also backup WAL/SHM if they exist
    if [[ -f "${DB_PATH}.wal" ]]; then
        cp "${DB_PATH}.wal" "${backup_path}.wal" 2>/dev/null || true
    fi
    if [[ -f "${DB_PATH}.shm" ]]; then
        cp "${DB_PATH}.shm" "${backup_path}.shm" 2>/dev/null || true
    fi
    
    return 0
}

# ============================================================================
# STEP 3: Check database integrity
# ============================================================================
step3_check_integrity() {
    log "Step 3: Checking database integrity..."
    
    if ! command -v sqlite3 &>/dev/null; then
        warn "sqlite3 command not found - attempting alternative integrity check"
        # Check if file is readable SQLite database via file signature
        if head -c 16 "${DB_PATH}" 2>/dev/null | grep -q "SQLite format 3"; then
            success "Database appears valid (SQLite header detected)"
            return 0
        else
            error "sqlite3 not available and file does not appear to be SQLite"
            return ${ERROR_CODE_100}
        fi
    fi
    
    local integrity_result
    integrity_result=$(sqlite3 "${DB_PATH}" "PRAGMA integrity_check;" 2>&1)
    
    if [[ "${integrity_result}" == "ok" ]]; then
        success "Integrity check passed: ok"
        return 0
    else
        error "Integrity check failed: ${integrity_result}"
        return ${ERROR_CODE_100}
    fi
}

# ============================================================================
# STEP 4: Remove WAL/SHM files to force restart
# ============================================================================
step4_remove_wal_shm() {
    log "Step 4: Removing WAL/SHM files..."
    
    local wal_removed=false
    local shm_removed=false
    
    if [[ -f "${DB_PATH}.wal" ]]; then
        local wal_size=$(du -h "${DB_PATH}.wal" | cut -f1)
        info "Removing WAL file (size: ${wal_size})"
        rm -f "${DB_PATH}.wal" && wal_removed=true || warn "Failed to remove WAL file"
    else
        info "No WAL file present"
    fi
    
    if [[ -f "${DB_PATH}.shm" ]]; then
        info "Removing SHM file"
        rm -f "${DB_PATH}.shm" && shm_removed=true || warn "Failed to remove SHM file"
    else
        info "No SHM file present"
    fi
    
    if [[ "${wal_removed}" == "true" ]] || [[ "${shm_removed}" == "true" ]]; then
        success "WAL/SHM files removed - database will restart cleanly"
    else
        info "No WAL/SHM files to remove"
    fi
    
    return 0
}

# ============================================================================
# STEP 5: Attempt recovery if corrupted
# ============================================================================
step5_recovery_dump() {
    log "Step 5: Attempting recovery via dump and recreate..."
    
    local temp_db="/tmp/itheris_recovery_$$"
    local dump_sql="${temp_db}.sql"
    
    info "Dumping database schema and data..."
    
    # Try to dump the database
    if ! sqlite3 "${DB_PATH}" ".dump" > "${dump_sql}" 2>&1; then
        error "Failed to dump database - corruption too severe"
        rm -f "${dump_sql}"
        return ${ERROR_CODE_100}
    fi
    
    info "Creating new database from dump..."
    
    # Create new database from dump
    if sqlite3 "${temp_db}" < "${dump_sql}" 2>&1; then
        # Verify new database integrity
        local new_integrity=$(sqlite3 "${temp_db}" "PRAGMA integrity_check;")
        if [[ "${new_integrity}" == "ok" ]]; then
            info "Replacing corrupted database with recovered copy..."
            mv "${temp_db}" "${DB_PATH}"
            rm -f "${dump_sql}"
            success "Database recovered successfully"
            return 0
        else
            warn "Recovered database still has integrity issues: ${new_integrity}"
        fi
    else
        warn "Failed to create database from dump"
    fi
    
    rm -f "${temp_db}" "${dump_sql}"
    return ${ERROR_CODE_100}
}

# ============================================================================
# STEP 6: Final verification
# ============================================================================
step6_final_check() {
    log "Step 6: Running final verification..."
    
    if ! command -v sqlite3 &>/dev/null; then
        info "Skipping sqlite3 verification (not available)"
        # At least verify the file exists and is readable
        if [[ -r "${DB_PATH}" ]]; then
            success "Database file is readable"
            return 0
        else
            error "Database file is not readable"
            return ${ERROR_CODE_100}
        fi
    fi
    
    # Check database is accessible
    if ! sqlite3 "${DB_PATH}" "SELECT 1;" &>/dev/null; then
        error "Database verification failed - cannot query database"
        return ${ERROR_CODE_100}
    fi
    
    # Check integrity again
    local integrity_result
    integrity_result=$(sqlite3 "${DB_PATH}" "PRAGMA integrity_check;" 2>&1)
    
    if [[ "${integrity_result}" == "ok" ]]; then
        success "Final integrity check passed"
        return 0
    else
        error "Final integrity check failed: ${integrity_result}"
        return ${ERROR_CODE_100}
    fi
}

# ============================================================================
# MAIN EXECUTION
# ============================================================================
main() {
    local start_time=$(date +%s)
    
    if [[ "${CHECK_ONLY}" == "true" ]]; then
        log "Running check-only mode (no modifications)"
        step1_check_database || exit 1
        step3_check_integrity && exit 0 || exit ${ERROR_CODE_100}
    fi
    
    # Execute recovery steps
    step1_check_database || {
        if [[ "${FORCE_RESET}" == "true" ]]; then
            warn "Force reset: skipping backup for missing database"
        else
            step4_remove_wal_shm  # Clean WAL/SHM even if DB missing
            error "Database does not exist - cannot recover"
            exit 1
        fi
    }
    
    step2_backup_database
    step4_remove_wal_shm
    
    local integrity_status=0
    step3_check_integrity || integrity_status=$?
    
    if [[ ${integrity_status} -ne 0 ]]; then
        warn "Database corruption detected (Error Code ${ERROR_CODE_100})"
        step5_recovery_dump && step3_check_integrity || {
            error "Recovery failed - manual intervention required"
            exit ${ERROR_CODE_100}
        }
    fi
    
    step6_final_check || exit ${ERROR_CODE_100}
    
    local end_time=$(date +%s)
    local duration=$((end_time - start_time))
    
    log "Recovery completed in ${duration} seconds"
    success "Database recovery completed successfully"
}

# Run main
main
exit 0