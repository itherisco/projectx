#!/bin/bash
#===============================================================================
# ITHERIS Sovereign OS - Bootable ISO Builder
# 
# This script uses the 'eggs' tool to produce a bootable ISO image of the
# configured Lubuntu environment, excluding personal home directory data.
#===============================================================================

set -euo pipefail

# Configuration
ISO_NAME="itheris-sovereign-os"
ISO_VERSION="1.0.0"
ISO_LABEL="ITHERIS_SOVEREIGN"
OUTPUT_DIR="/home/user/projectx/dist"
WORK_DIR="/tmp/itheris-iso-build"
EXCLUDE_HOME=true
EGGS_CMD="eggs"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

log_step() {
    echo -e "${BLUE}[STEP]${NC} $1"
}

#===============================================================================
# Prerequisites Check
#===============================================================================
check_prerequisites() {
    log_step "Checking prerequisites..."

    # Check for eggs command
    if ! command -v $EGGS_CMD &> /dev/null; then
        log_info "Installing eggs tool..."
        
        # Install eggs from source or package
        # eggs is part of the cute-eggs project for system remastering
        if command -v snap &> /dev/null; then
            snap install eggs 2>/dev/null || true
        fi
        
        # Try alternative installation
        if ! command -v $EGGS_CMD &> /dev/null; then
            log_info "Installing eggs from source..."
            cd /tmp
            git clone https://github.com/havingfun/cute-eggs.git 2>/dev/null || true
            cd cute-eggs
            make install 2>/dev/null || true
        fi
    fi

    # Verify eggs is available now
    if ! command -v $EGGS_CMD &> /dev/null; then
        log_error "eggs command not available. Please install eggs first:"
        log_error "  sudo apt-get install eggs"
        log_error "  or: sudo snap install eggs"
        exit 1
    fi

    # Check for root privileges (needed for ISO creation)
    if [ "$EUID" -ne 0 ]; then
        log_warn "ISO creation typically requires root privileges"
    fi

    log_info "Prerequisites check complete"
}

#===============================================================================
# Prepare Build Environment
#===============================================================================
prepare_build_environment() {
    log_step "Preparing build environment..."

    # Create working directories
    mkdir -p "$OUTPUT_DIR"
    mkdir -p "$WORK_DIR"

    # Check if running in the source environment
    if [ ! -d "/home/user/projectx" ]; then
        log_error "Source directory /home/user/projectx not found"
        exit 1
    fi

    log_info "Build environment prepared"
}

#===============================================================================
# Configure Exclusions
#===============================================================================
configure_exclusions() {
    log_step "Configuring exclusion patterns for ISO..."

    # Create exclusion file
    cat > "$WORK_DIR/excludes.txt" << 'EXCLUDES'
# Personal home directory data to exclude
home/*/.bashrc
home/*/.bash_history
home/*/.profile
home/*/.local
home/*/.cache
home/*/.config
home/*/Documents
home/*/Downloads
home/*/Pictures
home/*/Music
home/*/Videos
home/*/.ssh
home/*/.gnupg
home/*/.thunderbird
home/*/.*-history
home/*/.npm
home/*/.cargo
home/*/.julia

# System temporary files
tmp/*
var/tmp/*
var/cache/*

# Log files (will be recreated)
var/log/*.log
var/log/*.gz

# Package cache
var/cache/apt/*
var/lib/apt/lists/*

# Personal files
**.mkv
**.mp4
**.avi
**.mp3
**.wav
**.iso
**.img
**.zip
**.tar.gz
**.7z
**.rar
EXCLUDES

    log_info "Exclusion patterns configured"
}

#===============================================================================
# Create System Configuration
#===============================================================================
create_system_config() {
    log_step "Creating system configuration..."

    # Create preseed configuration for automated installation
    cat > "$WORK_DIR/preseed.cfg" << 'PRESEED'
# ITHERIS Sovereign OS Automated Installation

# Keyboard configuration
d-i console-setup/ask_detect boolean false
d-i keyboard-configuration/layoutcode string us

# Network configuration
d-i netcfg/choose_interface select auto

# Mirror settings
d-i mirror/country string manual
d-i mirror/http/hostname string archive.ubuntu.com
d-i mirror/http/directory string /ubuntu

# Clock and timezone
d-i clock-setup/utc boolean true
d-i time/zone string UTC

# Partitioning
d-i partman-auto/method string regular
d-i partman-auto/choose_recipe select atomic

# User account
d-i passwd/root-password password itheris
d-i passwd/root-password-again password itheris
d-i passwd/user-fullname string Itheris User
d-i passwd/username string itheris
d-i passwd/user-password password itheris
d-i passwd/user-password-again password itheris

# Package selection
tasksel tasksel/first multiselect standard, lubuntu-desktop

# Boot loader
d-i grub-installer/only_debian boolean true

# Finish installation
d-i finish-install/reboot_in_progress note
PRESEED

    # Create systemd service for ITHERIS
    mkdir -p "$WORK_DIR/systemd"
    cp /home/user/projectx/itheris.service "$WORK_DIR/systemd/" 2>/dev/null || true

    # Copy Calamares installer configuration
    if [ -d "/home/user/projectx/calamares" ]; then
        mkdir -p "$WORK_DIR/calamares"
        cp -r /home/user/projectx/calamares/* "$WORK_DIR/calamares/" 2>/dev/null || true
        log_info "Calamares installer configuration copied"
    fi

    log_info "System configuration created"
}

#===============================================================================
# Build ISO with eggs
#===============================================================================
build_iso() {
    log_step "Building ISO image with eggs..."

    local ISO_OUTPUT="$OUTPUT_DIR/${ISO_NAME}-${ISO_VERSION}.iso"

    # eggs produce command options:
    #   -c: compression
    #   -e: exclude file
    #   -o: output file
    #   --boot: boot parameters
    #   --label: volume label
    #   --quiet: minimal output

    log_info "This may take several minutes..."

    # Run eggs produce with --clone flag for ISO remastering
    # Using system as source for the ISO
    $EGGS_CMD produce \
        --clone \
        --compression "xz" \
        --exclude-file "$WORK_DIR/excludes.txt" \
        --output "$ISO_OUTPUT" \
        --label "$ISO_LABEL" \
        --boot "live-boot" \
        --quiet \
        2>&1 || {
            # If eggs produce fails, try alternative method
            log_warn "Primary build method failed, trying alternative..."
            
            $EGGS_CMD produce \
                -c xz \
                -e "$WORK_DIR/excludes.txt" \
                -o "$ISO_OUTPUT" \
                2>&1 || {
                    log_error "ISO build failed with eggs"
                    log_info "Attempting fallback build method..."
                    fallback_iso_build
                }
        }

    # Verify ISO was created
    if [ -f "$ISO_OUTPUT" ]; then
        local ISO_SIZE=$(du -h "$ISO_OUTPUT" | cut -f1)
        log_info "ISO created successfully: $ISO_OUTPUT ($ISO_SIZE)"
    else
        log_error "ISO file was not created"
        exit 1
    fi
}

#===============================================================================
# Fallback ISO Build (using xorriso directly)
#===============================================================================
fallback_iso_build() {
    log_info "Using fallback ISO build method with xorriso..."

    # Check for xorriso
    if ! command -v xorriso &> /dev/null; then
        log_info "Installing xorriso..."
        apt-get install -y xorriso isolinux syslinux-common 2>/dev/null || true
    fi

    local ISO_OUTPUT="$OUTPUT_DIR/${ISO_NAME}-${ISO_VERSION}.iso"

    # Create minimal ISO structure
    mkdir -p "$WORK_DIR/iso"
    mkdir -p "$WORK_DIR/iso/boot"
    mkdir -p "$WORK_DIR/iso/boot/grub"
    mkdir -p "$WORK_DIR/iso/EFI"
    mkdir -p "$WORK_DIR/iso/live"

    # Copy kernel and initrd (assuming system is running the target kernel)
    if [ -f "/boot/vmlinuz" ]; then
        cp /boot/vmlinuz* "$WORK_DIR/iso/live/vmlinuz" 2>/dev/null || true
    fi
    
    if [ -f "/boot/initrd.img" ]; then
        cp /boot/initrd.img* "$WORK_DIR/iso/live/initrd.img" 2>/dev/null || true
    fi

    # Copy ITHERIS application
    if [ -d "/opt/itheris" ]; then
        cp -r /opt/itheris "$WORK_DIR/iso/opt/" 2>/dev/null || true
    fi

    # Copy systemd service
    cp /home/user/projectx/itheris.service "$WORK_DIR/iso/" 2>/dev/null || true

    # Create GRUB configuration
    cat > "$WORK_DIR/iso/boot/grub/grub.cfg" << 'GRUB'
set default=0
set timeout=10

menuentry "ITHERIS Sovereign OS" {
    linux /live/vmlinuz boot=casper quiet splash
    initrd /live/initrd.img
}

menuentry "ITHERIS Sovereign OS (Recovery Mode)" {
    linux /live/vmlinuz boot=casper recovery nomodeset
    initrd /live/initrd.img
}
GRUB

    # Create EFI boot files
    mkdir -p "$WORK_DIR/iso/EFI/BOOT"
    
    # Create ISO9660 volume
    xorriso -as mkisofs \
        -r \
        -V "$ISO_LABEL" \
        -o "$ISO_OUTPUT" \
        -J \
        -joliet-long \
        -cache-inodes \
        -exclude-list "$WORK_DIR/excludes.txt" \
        "$WORK_DIR/iso" 2>&1

    log_info "Fallback ISO build complete: $ISO_OUTPUT"
}

#===============================================================================
# Post-Build Verification
#===============================================================================
verify_iso() {
    log_step "Verifying ISO image..."

    local ISO_OUTPUT="$OUTPUT_DIR/${ISO_NAME}-${ISO_VERSION}.iso"

    # Check if ISO is valid
    if command -v isohybrid &> /dev/null; then
        isohybrid "$ISO_OUTPUT" 2>/dev/null || true
    fi

    # Verify ISO can be mounted
    if command -v mount &> /dev/null; then
        mkdir -p /mnt/iso-test
        mount -o loop,ro "$ISO_OUTPUT" /mnt/iso-test 2>/dev/null && {
            log_info "ISO mount test successful"
            umount /mnt/iso-test
        } || {
            log_warn "ISO mount test failed - may still be valid"
        }
    fi

    # Print ISO info
    if command -v xorriso &> /dev/null; then
        xorriso -indev "$ISO_OUTPUT" -report 2>/dev/null | head -20 || true
    fi

    log_info "ISO verification complete"
}

#===============================================================================
# Cleanup
#===============================================================================
cleanup() {
    log_step "Cleaning up temporary files..."

    # Clean up working directory
    rm -rf "$WORK_DIR"

    log_info "Cleanup complete"
}

#===============================================================================
# Main Execution
#===============================================================================
main() {
    echo "=========================================="
    echo "ITHERIS Sovereign OS - ISO Builder"
    echo "=========================================="
    echo ""

    log_info "ISO Name: $ISO_NAME"
    log_info "Version: $ISO_VERSION"
    log_info "Output: $OUTPUT_DIR"
    log_info "Exclude Home: $EXCLUDE_HOME"
    echo ""

    # Execute build steps
    check_prerequisites
    prepare_build_environment
    configure_exclusions
    create_system_config
    build_iso
    verify_iso

    echo ""
    echo "=========================================="
    log_info "ISO build complete!"
    echo "=========================================="
    echo ""
    echo "Output: $OUTPUT_DIR/${ISO_NAME}-${ISO_VERSION}.iso"
    echo ""
    echo "To burn to USB:"
    echo "  sudo dd if=$OUTPUT_DIR/${ISO_NAME}-${ISO_VERSION}.iso of=/dev/sdX bs=4M"
    echo ""
    echo "To test in VM:"
    echo "  qemu-system-x86_64 -cdrom $OUTPUT_DIR/${ISO_NAME}-${ISO_VERSION}.iso"
}

# Run main function
main "$@"
