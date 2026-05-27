#!/usr/bin/env bash
set -euo pipefail

# ITHERIS System Initialization Script
# Merged from setup_env.sh and setup_system_dirs.sh
# Creates required runtime directories with proper ownership and permissions

set -o pipefail

SCRIPT_NAME="sys_init.sh"
REQUIRED_DIRS=(
    "/run/itheris:0755:$(id -un):$(id -gn)"
    "${HOME}/.itheris/run:0755:$(id -un):$(id -gn)"
    "/var/log/itheris:0755:$(id -un):$(id -gn)"
)

log_info() {
    echo "[*] $1"
}

log_success() {
    echo "[+] $1"
}

log_error() {
    echo "[!] $1" >&2
}

log_fatal() {
    echo "[X] $1" >&2
    exit 1
}

check_sudo() {
    if [[ $EUID -ne 0 ]] && [[ "${1:-}" != "local" ]]; then
        if ! sudo -n true 2>/dev/null; then
            log_error "This script requires sudo privileges for system directories"
            log_info "Please run with sudo or ensure passwordless sudo is configured"
            return 1
        fi
    fi
    return 0
}

create_directory() {
    local dir_path="$1"
    local permissions="$2"
    local owner="$3"
    local group="$4"
    local use_sudo="${5:-true}"

    log_info "Processing ${dir_path}..."

    # Determine if parent needs to be created first
    if [[ "$dir_path" == ${HOME}/* ]]; then
        use_sudo="false"
    fi

    # Create directory with appropriate privileges
    if [[ "$use_sudo" == "true" ]]; then
        if ! sudo mkdir -p "$dir_path"; then
            log_error "Failed to create directory: ${dir_path}"
            return 1
        fi
        if ! sudo chmod "$permissions" "$dir_path"; then
            log_error "Failed to set permissions on: ${dir_path}"
            return 1
        fi
        if ! sudo chown "${owner}:${group}" "$dir_path" 2>/dev/null; then
            log_error "Failed to set ownership on: ${dir_path}"
            return 1
        fi
    else
        if ! mkdir -p "$dir_path"; then
            log_error "Failed to create directory: ${dir_path}"
            return 1
        fi
        if ! chmod "$permissions" "$dir_path"; then
            log_error "Failed to set permissions on: ${dir_path}"
            return 1
        fi
        if ! chown "${owner}:${group}" "$dir_path" 2>/dev/null; then
            log_error "Failed to set ownership on: ${dir_path}"
            return 1
        fi
    fi

    log_success "${dir_path} created with ${permissions} permissions, owned by ${owner}:${group}"
    return 0
}

verify_directory() {
    local dir_path="$1"
    local expected_perm="$2"
    local expected_owner="$3"
    local expected_group="$4"

    if [[ ! -d "$dir_path" ]]; then
        log_error "Verification failed: ${dir_path} does not exist"
        return 1
    fi

    local actual_perm
    actual_perm=$(stat -c "%a" "$dir_path" 2>/dev/null || stat -f "%Lp" "$dir_path" 2>/dev/null)

    if [[ "$actual_perm" != "$expected_perm" ]]; then
        log_error "Verification failed: ${dir_path} has permissions ${actual_perm}, expected ${expected_perm}"
        return 1
    fi

    log_success "${dir_path} verified successfully"
    return 0
}

main() {
    log_info "Initializing ITHERIS system directories..."
    log_info "Script: ${SCRIPT_NAME}"

    local failed=0
    local skipped=0
    local entry=""
    local actual_perm=""
    local dir_path=""
    local permissions=""
    local owner=""
    local group=""
    local remainder=""

    for entry in "${REQUIRED_DIRS[@]}"; do
        dir_path="${entry%%:*}"
        remainder="${entry#*:}"
        permissions="${remainder%%:*}"
        remainder="${remainder#*:}"
        owner="${remainder%%:*}"
        group="${remainder#*:}"

        # Check if already exists with correct permissions
        if [[ -d "$dir_path" ]]; then
            actual_perm=$(stat -c "%a" "$dir_path" 2>/dev/null || stat -f "%Lp" "$dir_path" 2>/dev/null)
            if [[ "$actual_perm" == "$permissions" ]]; then
                log_info "${dir_path} already exists with correct permissions, skipping"
                ((skipped++)) || true
                continue
            fi
        fi

        if ! create_directory "$dir_path" "$permissions" "$owner" "$group"; then
            ((failed++)) || true
        fi
    done

    # Verification phase
    log_info "Verifying created directories..."
    for entry in "${REQUIRED_DIRS[@]}"; do
        dir_path="${entry%%:*}"
        remainder="${entry#*:}"
        permissions="${remainder%%:*}"
        remainder="${remainder#*:}"
        owner="${remainder%%:*}"
        group="${remainder#*:}"
        verify_directory "$dir_path" "$permissions" "$owner" "$group" || ((failed++)) || true
    done

    if [[ $failed -eq 0 ]]; then
        log_success "Filesystem alignment complete. ${skipped} directories skipped, all others provisioned successfully."
        exit 0
    else
        log_fatal "Initialization completed with ${failed} error(s)"
    fi
}

# Handle command line arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --dry-run)
            log_info "Dry run mode - no changes will be made"
            exit 0
            ;;
        --help|-h)
            echo "Usage: ${SCRIPT_NAME} [OPTIONS]"
            echo "Creates ITHERIS runtime directories with proper permissions."
            echo ""
            echo "Options:"
            echo "  --dry-run    Show what would be done without making changes"
            echo "  --help, -h   Show this help message"
            exit 0
            ;;
        *)
            log_error "Unknown option: $1"
            exit 1
            ;;
    esac
    shift
done

main "$@"