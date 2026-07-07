#!/bin/bash
#===============================================================================
# ITHERIS Sovereign OS - Environment Setup Script
# 
# This script prepares the runtime environment for the ITHERIS Sovereign OS
# by installing minimal Rust and Julia runtimes, pre-compiling dependencies,
# and configuring system permissions.
#===============================================================================

set -euo pipefail

# Configuration
PROJECT_ROOT="$(cd "$(dirname "$0")" && pwd)"
ITHERIS_INSTALL_DIR="${ITHERIS_INSTALL_DIR:-/opt/itheris}"
JULIA_VERSION="${JULIA_VERSION:-1.10.5}"
RUST_VERSION="${RUST_VERSION:-1.75.0}"
SOCKET_PATH="${SOCKET_PATH:-${HOME}/.itheris/run/itheris.sock}"
LOG_FILE="${LOG_FILE:-/var/log/itheris-setup.log}"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1" | tee -a "$LOG_FILE"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1" | tee -a "$LOG_FILE"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1" | tee -a "$LOG_FILE"
}

#===============================================================================
# Step 1: Install Minimal Rust Runtime
#===============================================================================
install_rust_runtime() {
    log_info "Installing minimal Rust runtime..."

    # Create installation directory
    mkdir -p "$ITHERIS_INSTALL_DIR/bin"

    # Check if rustup is available
    if command -v rustup &> /dev/null; then
        log_info "Using existing rustup installation"
        
        # Install minimal toolchain
        rustup install "$RUST_VERSION" --profile minimal
        
        # Create minimal Rust binaries
        rustup target add x86_64-unknown-linux-gnu
        rustup default "$RUST_VERSION"
    else
        log_warn "rustup not found - installing via official method"

        export CARGO_HOME="$ITHERIS_INSTALL_DIR/.cargo"
        export RUSTUP_HOME="$ITHERIS_INSTALL_DIR/.rustup"
        mkdir -p "$CARGO_HOME" "$RUSTUP_HOME"

        # Download and install rustup for minimal setup
        curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | \
            CARGO_HOME="$CARGO_HOME" RUSTUP_HOME="$RUSTUP_HOME" sh -s -- -y --default-toolchain "$RUST_VERSION" --profile minimal

        export PATH="$CARGO_HOME/bin:$PATH"
        rustup target add x86_64-unknown-linux-gnu
        rustup default "$RUST_VERSION"
    fi

    # Link rust binaries into the install bin directory
    if [ -d "$ITHERIS_INSTALL_DIR/.cargo/bin" ]; then
        ln -sf "$ITHERIS_INSTALL_DIR/.cargo/bin/cargo" "$ITHERIS_INSTALL_DIR/bin/cargo" 2>/dev/null || true
        ln -sf "$ITHERIS_INSTALL_DIR/.cargo/bin/rustc" "$ITHERIS_INSTALL_DIR/bin/rustc" 2>/dev/null || true
        ln -sf "$ITHERIS_INSTALL_DIR/.cargo/bin/rustup" "$ITHERIS_INSTALL_DIR/bin/rustup" 2>/dev/null || true
    fi

    # Symlink runtime binaries to a global bin path if available
    if [ -d "/usr/local/bin" ]; then
        ln -sf "$ITHERIS_INSTALL_DIR/.cargo/bin/cargo" /usr/local/bin/cargo 2>/dev/null || true
        ln -sf "$ITHERIS_INSTALL_DIR/.cargo/bin/rustc" /usr/local/bin/rustc 2>/dev/null || true
        ln -sf "$ITHERIS_INSTALL_DIR/.cargo/bin/rustup" /usr/local/bin/rustup 2>/dev/null || true
    fi

    # Build the warden binary if source exists
    if [ -d "$PROJECT_ROOT/itheris-daemon" ]; then
        log_info "Building Rust Warden..."
        cd "$PROJECT_ROOT/itheris-daemon"
        cargo build --release --bin warden 2>/dev/null || \
        cargo build --release 2>/dev/null || true
        
        # Copy binary to installation directory
        if [ -f "target/release/itheris-daemon" ]; then
            cp target/release/itheris-daemon "$ITHERIS_INSTALL_DIR/bin/itheris-warden"
            chmod +x "$ITHERIS_INSTALL_DIR/bin/itheris-warden"
            log_info "Warden binary installed to $ITHERIS_INSTALL_DIR/bin/itheris-warden"
        fi
    fi

    log_info "Rust runtime installation complete"
}

#===============================================================================
# Step 2: Install Minimal Julia Runtime
#===============================================================================
install_julia_runtime() {
    log_info "Installing minimal Julia runtime..."

    # Create Julia installation directory
    mkdir -p "$ITHERIS_INSTALL_DIR/julia"

    JULIA_INSTALL_DIR="$ITHERIS_INSTALL_DIR/julia-$JULIA_VERSION"

    # Check if Julia is already installed
    if [ -d "$JULIA_INSTALL_DIR" ]; then
        log_info "Julia $JULIA_VERSION already installed"
    else
        log_info "Downloading Julia $JULIA_VERSION..."

        # Detect architecture
        ARCH=$(uname -m)
        if [ "$ARCH" = "x86_64" ]; then
            JULIA_ARCH="x64"
            JULIA_FILENAME_ARCH="x86_64"
        elif [ "$ARCH" = "aarch64" ]; then
            JULIA_ARCH="aarch64"
            JULIA_FILENAME_ARCH="aarch64"
        else
            JULIA_ARCH="x64"
            JULIA_FILENAME_ARCH="x86_64"
        fi

        JULIA_VERSION_DIR=$(echo "$JULIA_VERSION" | cut -d. -f1-2)
        JULIA_TAR="julia-$JULIA_VERSION-linux-$JULIA_FILENAME_ARCH.tar.gz"

        # Try known Julia archive URL patterns
        CANDIDATE_URLS=(
            "https://julialang-s3.julialang.org/bin/linux/$JULIA_ARCH/$JULIA_VERSION_DIR/$JULIA_TAR"
            "https://julialang-s3.julialang.org/bin/linux/$JULIA_ARCH/$JULIA_VERSION/$JULIA_TAR"
            "https://julialang-s3.julialang.org/bin/linux/x86_64/$JULIA_VERSION_DIR/$JULIA_TAR"
            "https://julialang-s3.julialang.org/bin/linux/x86_64/$JULIA_VERSION/$JULIA_TAR"
        )

        cd /tmp
        rm -f "$JULIA_TAR"
        JULIA_URL=""
        for candidate in "${CANDIDATE_URLS[@]}"; do
            log_info "Trying Julia download URL: $candidate"
            if curl -fL -o "$JULIA_TAR" "$candidate" --progress-bar; then
                JULIA_URL="$candidate"
                break
            fi
        done

        if [ -z "$JULIA_URL" ]; then
            log_error "Failed to download Julia from any known URL"
            printf '%s\n' "${CANDIDATE_URLS[@]}" >> "$LOG_FILE"
            return 1
        fi

        if ! tar -xzf "$JULIA_TAR" -C "$ITHERIS_INSTALL_DIR"; then
            log_warn "Julia archive extraction failed; checking downloaded file type"
            file "$JULIA_TAR" >> "$LOG_FILE" 2>&1 || true
            if ! tar -xf "$JULIA_TAR" -C "$ITHERIS_INSTALL_DIR" 2>>"$LOG_FILE"; then
                log_error "Failed to extract Julia archive from $JULIA_TAR"
                return 1
            fi
        fi
        mv "$ITHERIS_INSTALL_DIR/julia-$JULIA_VERSION" "$JULIA_INSTALL_DIR" 2>/dev/null || true
        rm -f "$JULIA_TAR"

        log_info "Julia $JULIA_VERSION installed to $JULIA_INSTALL_DIR"
    fi

    # Create symlink
    ln -sf "$JULIA_INSTALL_DIR/bin/julia" "$ITHERIS_INSTALL_DIR/bin/julia"
    if [ -d "/usr/local/bin" ]; then
        ln -sf "$JULIA_INSTALL_DIR/bin/julia" /usr/local/bin/julia 2>/dev/null || true
    fi

    # Configure Julia environment
    export JULIA_DEPOT_PATH="$ITHERIS_INSTALL_DIR/.julia"
    mkdir -p "$JULIA_DEPOT_PATH"

    log_info "Julia runtime installation complete"
}

#===============================================================================
# Step 3: Pre-compile Julia Dependencies
#===============================================================================
precompile_julia_deps() {
    log_info "Pre-compiling Julia dependencies in $ITHERIS_INSTALL_DIR..."

    export JULIA_DEPOT_PATH="$ITHERIS_INSTALL_DIR/.julia"
    export JULIA_PROJECT="$PROJECT_ROOT/adaptive-kernel"

    JULIA_BIN="$ITHERIS_INSTALL_DIR/bin/julia"

    if [ ! -f "$JULIA_BIN" ]; then
        log_error "Julia binary not found at $JULIA_BIN"
        return 1
    fi

    # Create precompile script using the project's setup_environment.jl
    if [ -f "$PROJECT_ROOT/adaptive-kernel/src/setup_environment.jl" ]; then
        log_info "Using project's setup_environment.jl for dependency installation"
        cp "$PROJECT_ROOT/adaptive-kernel/src/setup_environment.jl" /tmp/precompile_julia.jl
    else
        # Fallback inline script
        cat > /tmp/precompile_julia.jl << PRECOMPILE_SCRIPT
using Pkg

# Set up depot path
ENV["JULIA_DEPOT_PATH"] = "/opt/itheris/.julia"

# Activate the project
try
    Pkg.activate("$PROJECT_ROOT/adaptive-kernel")
    
    # Resolve and precompile all dependencies
    Pkg.resolve()
    Pkg.precompile()
    
    println("Julia dependencies pre-compiled successfully")
catch e
    println("Error during precompilation: ", e)
    # Try with default environment as fallback
    try
        Pkg.precompile()
        println("Default environment pre-compiled")
    end
end
PRECOMPILE_SCRIPT
    fi

    # Run precompilation
    log_info "Running Julia dependency pre-compilation (this may take several minutes)..."
    "$JULIA_BIN" --batch --optimize=3 /tmp/precompile_julia.jl >> "$LOG_FILE" 2>&1 || true

    # Precompile common system images for faster startup
    log_info "Generating system image for faster startup..."
    cat > /tmp/sysimg_precompile.jl << 'SYSIMG_SCRIPT'
using PackageCompiler
create_sysimage(:Distributed; sysimage_path="/opt/itheris/sysimg.so", precompile_execution_file=String[])
SYSIMG_SCRIPT

    # Note: PackageCompiler is optional, continue if it fails
    "$JULIA_BIN" --batch /tmp/sysimg_precompile.jl >> "$LOG_FILE" 2>&1 || \
        log_warn "System image generation skipped (PackageCompiler not available)"

    # Copy kernel scripts and make them executable
    if [ -d "$PROJECT_ROOT/adaptive-kernel" ]; then
        cp -r "$PROJECT_ROOT/adaptive-kernel"/* "$ITHERIS_INSTALL_DIR/" 2>/dev/null || true
        find "$ITHERIS_INSTALL_DIR" -name "*.jl" -exec chmod +x {} \; 2>/dev/null || true
    fi

    log_info "Julia dependency pre-compilation complete"
}

#===============================================================================
# Step 4: Set up Socket Permissions
#===============================================================================
setup_socket_permissions() {
    log_info "Configuring socket permissions for $SOCKET_PATH..."

    # Create socket directory
    mkdir -p "$(dirname "$SOCKET_PATH")"

    # Create socket with proper permissions
    if [ -S "$SOCKET_PATH" ]; then
        log_info "Socket already exists, updating permissions"
    else
        # Create a placeholder socket file
        touch "$SOCKET_PATH"
    fi

    # Set ownership to itheris group
    if getent group itheris &>/dev/null; then
        chown root:itheris "$SOCKET_PATH"
    else
        log_warn "Group 'itheris' does not exist, using root"
        chown root:root "$SOCKET_PATH"
    fi

    # Set permissions (660 - owner and group can read/write)
    chmod 660 "$SOCKET_PATH"

    # Ensure directory permissions
    chmod 755 "$(dirname "$SOCKET_PATH")"

    # Verify permissions
    CURRENT_PERMS=$(stat -c "%a" "$SOCKET_PATH" 2>/dev/null || echo "unknown")
    log_info "Socket permissions set to: $CURRENT_PERMS"

    # Create udev rule for persistent socket permissions (if applicable)
    if [ -d "/etc/udev/rules.d" ]; then
        cat > /etc/udev/rules.d/99-itheris.socket.rules << 'UDEV_RULE'
# ITHERIS socket permissions - ensure proper permissions on socket directory
SUBSYSTEM=="socket", KERNEL=="itheris.sock", OWNER="root", GROUP="itheris", MODE="0660"
UDEV_RULE
        log_info "Udev rule created for socket permissions"
    fi

    log_info "Socket permissions configured successfully"
}

#===============================================================================
# Step 5: Generate Security Secrets
#===============================================================================
generate_secrets() {
    log_info "Generating security secrets for Sovereign mode..."
    
    if [ -f "$PROJECT_ROOT/scripts/generate_secrets.sh" ]; then
        bash "$PROJECT_ROOT/scripts/generate_secrets.sh" 2>/dev/null || true
    else
        # Inline fallback for secret generation
        mkdir -p "${HOME}/.itheris/run" "${HOME}/.itheris/logs" "${HOME}/.itheris/data"
        chmod 700 "${HOME}/.itheris" 2>/dev/null || true
        
        SECRETS_FILE="${HOME}/.itheris/secrets.env"
        [ -f "${SECRETS_FILE}" ] && source "${SECRETS_FILE}" 2>/dev/null || true
        
        if [ -z "${JARVIS_FLOW_INTEGRITY_SECRET:-}" ]; then
            JARVIS_FLOW_INTEGRITY_SECRET=$(openssl rand -hex 32 2>/dev/null || echo "")
            if [ -n "$JARVIS_FLOW_INTEGRITY_SECRET" ]; then
                echo "export JARVIS_FLOW_INTEGRITY_SECRET='${JARVIS_FLOW_INTEGRITY_SECRET}'" >> "${SECRETS_FILE}" 2>/dev/null || true
            fi
        fi
        
        if [ -z "${ITHERIS_SECURE_KEY:-}" ]; then
            ITHERIS_SECURE_KEY=$(openssl rand -hex 32 2>/dev/null || echo "")
            if [ -n "$ITHERIS_SECURE_KEY" ]; then
                echo "export ITHERIS_SECURE_KEY='${ITHERIS_SECURE_KEY}'" >> "${SECRETS_FILE}" 2>/dev/null || true
            fi
        fi
    fi
    
    log_info "Security secrets ready"
}

#===============================================================================
# Step 6: Final Configuration
#===============================================================================
final_configuration() {
    log_info "Performing final configuration..."

    # Create required directories
    mkdir -p "$ITHERIS_INSTALL_DIR/logs"
    mkdir -p "$ITHERIS_INSTALL_DIR/config"
    mkdir -p "$ITHERIS_INSTALL_DIR/data"

    # Copy configuration files
    if [ -f "$PROJECT_ROOT/config.toml" ]; then
        cp "$PROJECT_ROOT/config.toml" "$ITHERIS_INSTALL_DIR/config/"
    fi

    # Set ownership
    if getent passwd itheris &>/dev/null; then
        chown -R itheris:itheris "$ITHERIS_INSTALL_DIR" 2>/dev/null || true
    fi

    # Create environment file
    cat > "$ITHERIS_INSTALL_DIR/environment.env" << ENV_FILE
# ITHERIS Sovereign OS Environment Configuration
RUST_LOG=info
JULIA_DEPOT_PATH=$ITHERIS_INSTALL_DIR/.julia
JULIA_PROJECT=$ITHERIS_INSTALL_DIR/adaptive-kernel
CARGO_HOME=$ITHERIS_INSTALL_DIR/.cargo
RUSTUP_HOME=$ITHERIS_INSTALL_DIR/.rustup
ITHERIS_HOME=$ITHERIS_INSTALL_DIR
ITHERIS_SOCKET=$SOCKET_PATH
PATH=$ITHERIS_INSTALL_DIR/bin:$ITHERIS_INSTALL_DIR/.cargo/bin:$PATH
ENV_FILE

    log_info "Environment file created at $ITHERIS_INSTALL_DIR/environment.env"

    # Install systemd service
    if [ -f "$PROJECT_ROOT/itheris.service" ]; then
        cp "$PROJECT_ROOT/itheris.service" /etc/systemd/system/
        if command -v systemctl &>/dev/null; then
            systemctl daemon-reload
            log_info "Systemd service installed"
        else
            log_warn "systemctl not available; service file copied but daemon reload skipped"
        fi
    fi

    log_info "Final configuration complete"
}

#===============================================================================
# Main Execution
#===============================================================================
main() {
    log_info "=========================================="
    log_info "ITHERIS Sovereign OS - Environment Setup"
    log_info "=========================================="

    # Check for root privileges
    if [ "$EUID" -ne 0 ]; then
        log_warn "Not running as root - some operations may fail"
    fi

    # Create log directory
    mkdir -p "$(dirname "$LOG_FILE")"

    # Execute setup steps
    install_rust_runtime
    install_julia_runtime
    precompile_julia_deps
    setup_socket_permissions
    generate_secrets
    final_configuration

    log_info "=========================================="
    log_info "Environment setup complete!"
    log_info "=========================================="
    log_info "Installation directory: $ITHERIS_INSTALL_DIR"
    log_info "Socket path: $SOCKET_PATH"
    log_info ""
    log_info "To start ITHERIS Warden:"
    log_info "  systemctl start itheris"
    log_info ""
    log_info "To enable on boot:"
    log_info "  systemctl enable itheris"
}

# Run main function
main "$@"
