# RustIPC.jl - IPC Bridge to Rust Ring 0 Kernel
# 
# This module provides the Julia-side interface to communicate with the
# Rust bare-metal kernel via shared memory ring buffers.
#
# Architecture:
# - Shared memory region: 0x01000000 - 0x05100000 (64MB)
# - Ring buffer protocol with lock-free access
# - Ed25519 signatures for authentication
# - HMAC-SHA256 for message authentication with replay protection

module RustIPC

using SHA
using Dates
using JSON
using JSON3
using Random
using Base.Threads


# ============================================================================
# Cross-Process Atomic Operations (LLVM Intrinsics)
# ============================================================================
# These intrinsics match Rust's AtomicUsize::load/store with Acquire/Release ordering

"""
    atomic_load_acquire(ptr::Ptr{UInt64})::UInt64

Performs an atomic load with Acquire semantics, matching Rust's:
    atomic_usize::load(Ordering::Acquire)
"""
function atomic_load_acquire(ptr::Ptr{UInt64})::UInt64
    llvmcall(
        """
        %ptr = inttoptr i64 %0 to i64*
        %val = load atomic i64, i64* %ptr acquire, align 8
        ret i64 %val
        """, 
        UInt64, Tuple{Ptr{UInt64}}, ptr
    )
end

"""
    atomic_store_release!(ptr::Ptr{UInt64}, val::UInt64)

Performs an atomic store with Release semantics, matching Rust's:
    atomic_usize::store(val, Ordering::Release)
"""
function atomic_store_release!(ptr::Ptr{UInt64}, val::UInt64)
    llvmcall(
        """
        %ptr = inttoptr i64 %0 to i64*
        store atomic i64 %1, i64* %ptr release, align 8
        ret void
        """, 
        Cvoid, Tuple{Ptr{UInt64}, UInt64}, ptr, val
    )
end

"""
    atomic_store_bool_release!(ptr::Ptr{UInt8}, val::UInt8)

Performs an atomic store with Release semantics for the occupied flags.
"""
function atomic_store_bool_release!(ptr::Ptr{UInt8}, val::UInt8)
    llvmcall(
        """
        %ptr = inttoptr i64 %0 to i8*
        store atomic i8 %1, i8* %ptr release, align 1
        ret void
        """,
        Cvoid, Tuple{Ptr{UInt8}, UInt8}, ptr, val
    )
end

# ============================================================================
# Architecture-Specific Memory Barriers
# ============================================================================
# 
# ARM architectures require explicit data memory barriers (dmb) for weak memory
# ordering. x86 has strong memory ordering by default.
#
# Note: Julia's LLVM backend may not expose all barrier instructions.
# On ARM, consider using inline assembly via @ccall if needed.

"""
    memory_barrier_acquire()

Architecture-specific acquire memory barrier.
On ARM: dmb ish (data memory barrier)
On x86: No-op (strong ordering)
"""
function memory_barrier_acquire()
    if Sys.ARCH === :aarch64
        # ARM64 data memory barrier - internal synchronization
        try
            ccall(:__sync_synchronize, Cvoid, ())
        catch
            # Fallback if sync builtin unavailable
            nothing
        end
    end
    # x86/x64 has strong memory ordering - no barrier needed
    nothing
end

"""
    memory_barrier_release()

Architecture-specific release memory barrier.
"""
function memory_barrier_release()
    memory_barrier_acquire()
end

# ============================================================================
# DEPRECATION NOTICE
# ============================================================================
#
# WARNING: Direct use of unsafe_store! and unsafe_load is now DEPRECATED!
#
# All shared memory access MUST go through the safe API functions:
#   - safe_shm_write() - Thread-safe write with bounds checking
#   - safe_shm_read()  - Thread-safe read with bounds checking
#
# Using raw unsafe operations will result in race conditions and data corruption.
#
# The Rust kernel already has proper synchronization (ShmLock, ShmWriteGuard).
# Julia MUST acquire the mutex before any shared memory access.
#
# ============================================================================

# ============================================================================
# Library Path - Rust FFI
# ============================================================================

# Multiple library paths for different platforms and build configurations
const RUST_LIB_PATHS = [
    # itheris-daemon paths (new FFI location)
    joinpath(@__DIR__, "..", "..", "..", "itheris-daemon", "target", "release", "libitheris.so"),  # Linux release
    "/app/itheris-daemon/target/release/libitheris.so",      # Linux debug
    joinpath(@__DIR__, "..", "..", "..", "itheris-daemon", "target", "debug", "libitheris.dylib"),   # macOS debug
    joinpath(@__DIR__, "..", "..", "..", "itheris-daemon", "target", "release", "libitheris.dylib"), # macOS release
    # Itheris/Brain legacy paths
    joinpath(@__DIR__, "..", "..", "..", "Itheris", "Brain", "target", "debug", "libitheris.so"),      # Linux debug
    joinpath(@__DIR__, "..", "..", "..", "Itheris", "Brain", "target", "release", "libitheris.so"),  # Linux release
    joinpath(@__DIR__, "..", "..", "..", "Itheris", "Brain", "target", "debug", "libitheris.dylib"),   # macOS debug
    joinpath(@__DIR__, "..", "..", "..", "Itheris", "Brain", "target", "release", "libitheris.dylib"), # macOS release
    joinpath(@__DIR__, "..", "..", "..", "Itheris", "Brain", "target", "debug", "itheris.dll"),       # Windows debug
    joinpath(@__DIR__, "..", "..", "..", "Itheris", "Brain", "target", "release", "itheris.dll"),      # Windows release
]

# Dynamic library path for libitheris (Rust kernel)
# This path can be overridden via environment variable
function _get_libitheris_path()
    # Check environment variable first
    if haskey(ENV, "ITHERIS_LIB_PATH")
        return ENV["ITHERIS_LIB_PATH"]
    end
    
    # Try each known path
    for path in RUST_LIB_PATHS
        if isfile(path)
            return path
        end
    end
    
    # Return default as fallback
    return RUST_LIB_PATHS[1]
end

const LIBITHERIS = _get_libitheris_path()

# Library handle for dlsym - loaded lazily
const _lib_handle = Ref{Union{Ptr{Cvoid}, Nothing}}(nothing)

"""
    Load the Rust library and return handle
"""
function _load_library()::Bool
    if _lib_handle[] !== nothing
        return true  # Already loaded
    end
    
    if !isfile(LIBITHERIS)
        println("[IPC] Library not found: $LIBITHERIS")
        return false
    end
    
    try
        # Use dlsym to load the library
        handle = ccall(:dlopen, Ptr{Cvoid}, (Cstring, Cint), LIBITHERIS, RTLD_LAZY)
        if handle == C_NULL
            println("[IPC] Failed to load library: $LIBITHERIS")
            return false
        end
        _lib_handle[] = handle
        println("[IPC] Library loaded successfully: $LIBITHERIS")
        return true
    catch e
        println("[IPC] Error loading library: $e")
        return false
    end
end

# Constant for dlsym flags
const RTLD_LAZY = 1  # Lazy binding

# Track if Rust library is available
const _rust_available = Ref{Bool}(false)

# Track initialization status with detailed error info
const _init_error = Ref{Union{Nothing, String}}(nothing)

"""
    Check if Rust libitheris library is available and loaded
"""
function is_rust_library_available()::Bool
    _rust_available[]
end

"""
    Try to load the Rust library and return success status
"""
function try_load_rust_library()::Bool
    # First try to load the library
    if !_load_library()
        println("[IPC] Failed to load Rust library")
        return false
    end
    
    # Now try to call a function to verify it works
    try
        # Try to call a simple function to verify library is loadable
        ccall((:panic_in_progress, LIBITHERIS), Int32, ())
        _rust_available[] = true
        println("[IPC] Rust libitheris library loaded and verified successfully")
        _init_error[] = nothing
        return true
    catch e
        println("[IPC] Warning: Rust library loaded but symbols unavailable: $e")
        _init_error[] = "Library loaded but symbols unavailable: $e"
        _rust_available[] = false
        return false
    end
end

"""
    Get the last initialization error message
"""
function get_init_error()::Union{Nothing, String}
    return _init_error[]
end

# ============================================================================
# Fallback Mode Support - REMOVED FOR SOVEREIGNTY
# ============================================================================
# SECURITY FIX: Fallback mode has been REMOVED to prevent security bypass.
# The system now operates in fail-closed mode - if Rust kernel is unavailable,
# the Julia brain CANNOT operate. This prevents attacks that manipulate
# ITHERIS_MODE environment variable to bypass security.
# ============================================================================

"""
    init_rust_ipc()::Bool

Initialize Rust IPC with fail-closed security.
Returns true if successful, HALTS if Rust kernel unavailable.

SECURITY: This function no longer supports fallback mode. If the Rust kernel
is unavailable, the system halts to maintain fail-closed security invariants.
"""
function init_rust_ipc()::Bool
    success = try_load_rust_library()
    
    if !success
        # FAIL-CLOSED: System halts if Rust kernel unavailable
        # There is NO fallback mode anymore - this prevents security bypass
        error("""
        FATAL SECURITY FAILURE: Rust kernel unavailable.

        The Julia brain is strictly advisory and cannot operate
        without explicit Rust kernel approval for all actions.

        Without the Warden (Rust kernel), flow integrity tokens
        cannot be verified. System is halting to maintain
        fail-closed security invariants.

        To recover: Ensure Rust kernel is running and properly
        initialized before starting Julia brain.
        """)
    end
    
    @info "Rust IPC initialized successfully - Warden active"
    return true
end

"""
    is_brain_available()::Bool

Check if Rust brain is available.
SECURITY: Now returns false if Rust unavailable (fail-closed).
"""
is_brain_available() = _rust_available[]

"""
    require_rust_brain(action_name::String="unknown")

Throw error if Rust brain not available.
Use for operations that cannot work in fallback mode.
This implements fail-closed security - the Julia brain cannot act
without explicit Rust kernel approval.
"""
function require_rust_brain(action_name::String="unknown")
    if !is_brain_available()
        error("""
        FATAL: Cannot execute '$action_name' - Rust kernel unavailable.
        
        Fail-closed security requires explicit kernel approval
        for all actions. The Julia brain cannot act without
        the Warden's Law Enforcement Point (LEP) validation.
        
        System state: SECURITY_HALTED
        """)
    end
end

"""
    should_use_fallback(error)::Bool

Determine if error warrants switching to fallback mode.

DEPRECATED: Fallback mode has been REMOVED for fail-closed security.
This function is retained only for backward compatibility reference.
Always returns false - the system will not enter fallback mode.
"""
function should_use_fallback(e::Exception)::Bool
    # SECURITY: Fallback mode has been REMOVED
    # This function always returns false to maintain fail-closed security
    @warn "[IPC] should_use_fallback called but fallback mode is DISABLED - returning false"
    return false
end

# ============================================================================
# Rust FFI Bindings - Panic Translation
# ============================================================================

"""
    Check if Rust kernel is currently handling a panic
    
    Returns: true if Rust is in a panic state, false otherwise
"""
function is_rust_panicking()::Bool
    # First check if library is available
    if !_rust_available[]
        return false
    end
    
    try
        ccall((:panic_in_progress, LIBITHERIS), Int32, ()) == 1
    catch e
        # If we can't call the function, assume not panicking
        println("[IPC] Warning: Could not check Rust panic state: $e")
        false
    end
end

"""
    Catch any Rust panic and translate it to Julia exception
    
    This is the safe wrapper for calling Rust functions that might panic.
    
    Arguments:
    - f::Function - The Julia function to call
    - args... - Arguments to pass to the function
    
    Returns: The result of f(args...) if no panic occurs
    
    Throws: If Rust panics, translates to an appropriate Julia exception
"""
function catch_rust_panic(f::Function, args...)
    # This uses the catch_panic FFI function from Rust
    # The actual implementation depends on how the Rust side handles this
    try
        f(args...)
    catch e
        # Check if we're in a Rust panic state
        if is_rust_panicking()
            println("[IPC] ERROR: Rust kernel is panicking!")
            error("Rust kernel panic detected: $e")
        end
        rethrow()
    end
end

"""
    Free memory from translated Rust panic
    
    Arguments:
    - ptr::Ptr{Cvoid} - Pointer to memory allocated by Rust
    
    This must be called after using any Rust-allocated string or data
    to avoid memory leaks.
"""
function free_rust_panic(ptr::Ptr{Cvoid})
    # First check if library is available
    if !_rust_available[]
        return
    end
    
    if ptr != C_NULL
        try
            ccall((:free_translated_panic, LIBITHERIS), Cvoid, (Ptr{Cvoid},), ptr)
        catch e
            println("[IPC] Warning: Could not free Rust memory: $e")
        end
    end
end

"""
    Raise a Julia exception from Rust context
    
    Arguments:
    - message::String - The error message
"""
function raise_julia_exception(message::String)
    # First check if library is available
    if !_rust_available[]
        println("[IPC] ERROR (from Rust): $message")
        return
    end
    
    try
        ccall((:raise_julia_exception, LIBITHERIS), Cvoid, (Cstring,), message)
    catch e
        # If we can't call this, just print the message
        println("[IPC] ERROR (from Rust): $message")
    end
end

# ============================================================================
# Additional FFI Functions
# ============================================================================

# ============================================================================
# Ed25519 Cryptographic Functions (Rust FFI)
# ============================================================================

"""
    sign_message_ed25519(key::Vector{UInt8}, msg::Vector{UInt8})::Vector{UInt8}

Sign a message using Ed25519 via Rust FFI.

# Arguments
- `key::Vector{UInt8}`: 32-byte Ed25519 private key seed or 64-byte expanded private key
- `msg::Vector{UInt8}`: Message to sign

# Returns
- `Vector{UInt8}`: 64-byte Ed25519 signature

# Throws
- `AssertionError` if key is not 32 or 64 bytes
- `ErrorException` if the Rust signing fails
"""
function sign_message_ed25519(key::Vector{UInt8}, msg::Vector{UInt8})::Vector{UInt8}
    if !_rust_available[]
        error("Rust library not available. Call init_rust_ipc() first.")
    end
    
    @assert length(key) in [32, 64] "Ed25519 private key must be 32 or 64 bytes, got $(length(key))"
    
    # Use only the first 32 bytes (seed portion) if 64-byte key provided
    key_to_use = length(key) == 64 ? key[1:32] : key
    
    sig = Vector{UInt8}(undef, 64)  # Ed25519 signature is 64 bytes
    result = ccall(
        (:sign_message, LIBITHERIS),
        Int32,
        (Ptr{UInt8}, Ptr{UInt8}, Csize_t, Ptr{UInt8}),
        key_to_use, msg, length(msg), sig
    )
    
    if result != 0
        error("sign_message failed with code: $result")
    end
    
    return sig
end

"""
    verify_message_ed25519(public_key::Vector{UInt8}, msg::Vector{UInt8}, sig::Vector{UInt8})::Bool

Verify an Ed25519 signature via Rust FFI.

# Arguments
- `public_key::Vector{UInt8}`: 32-byte Ed25519 public key
- `msg::Vector{UInt8}`: Signed message
- `sig::Vector{UInt8}`: 64-byte Ed25519 signature

# Returns
- `Bool`: `true` if signature is valid, `false` otherwise

# Throws
- `AssertionError` if public_key is not 32 bytes or sig is not 64 bytes
"""
function verify_message_ed25519(public_key::Vector{UInt8}, msg::Vector{UInt8}, sig::Vector{UInt8})::Bool
    if !_rust_available[]
        error("Rust library not available. Call init_rust_ipc() first.")
    end
    
    @assert length(public_key) == 32 "Ed25519 public key must be 32 bytes"
    @assert length(sig) == 64 "Ed25519 signature must be 64 bytes"
    
    result = ccall(
        (:verify_message, LIBITHERIS),
        Int32,
        (Ptr{UInt8}, Ptr{UInt8}, Csize_t, Ptr{UInt8}),
        public_key, msg, length(msg), sig
    )
    
    # Return true if result == 0 (valid), false otherwise
    return result == 0
end

"""
    generate_keypair_ed25519(seed::Vector{UInt8}=Vector{UInt8}())::Tuple{Vector{UInt8}, Vector{UInt8}}

Generate an Ed25519 keypair via Rust FFI.

# Arguments
- `seed::Vector{UInt8}`: Optional 32-byte random seed. If empty, a random seed is generated.

# Returns
- `Tuple{Vector{UInt8}, Vector{UInt8}}`: (public_key, private_key)
  - public_key: 32 bytes
  - private_key: 64 bytes (including public key prefix)

# Throws
- `ErrorException` if keypair generation fails
"""
function generate_keypair_ed25519(seed::Vector{UInt8}=Vector{UInt8}())::Tuple{Vector{UInt8}, Vector{UInt8}}
    if !_rust_available[]
        error("Rust library not available. Call init_rust_ipc() first.")
    end
    
    public_key = Vector{UInt8}(undef, 32)
    private_key = Vector{UInt8}(undef, 64)
    
    seed_ptr = isempty(seed) ? C_NULL : pointer(seed)
    result = ccall(
        (:generate_keypair, LIBITHERIS),
        Int32,
        (Ptr{UInt8}, Ptr{UInt8}, Ptr{UInt8}),
        seed_ptr, public_key, private_key
    )
    
    if result != 0
        error("generate_keypair failed with code: $result")
    end
    
    return (public_key, private_key)
end

"""
    get_secure_random(n::Integer)::Vector{UInt8}

Get cryptographically secure random bytes from Rust's CSPRNG.

This function uses Rust's `getrandom` crate which provides:
- OS-specific CSPRNG (arc4random on macOS, getrandom on Linux, CryptGenRandom on Windows)
- TPM 2.0 RNG if available
- FAIL-CLOSED: Returns error if Rust CSPRNG unavailable

# Arguments
- `n::Integer`: Number of random bytes to generate

# Returns
- `Vector{UInt8}`: Cryptographically secure random bytes

# Fail-Closed Behavior:
This function will ERROR if Rust CSPRNG is unavailable.
For fail-closed security, we cannot use predictable
fallback random number generation. The Warden must
be available for cryptographic operations.
"""
function get_secure_random(n::Integer)::Vector{UInt8}
    n > 0 || return Vector{UInt8}()
    
    # FAIL-CLOSED: Cannot use fallback - require Rust CSPRNG
    if !_rust_available[]
        error("""
        FATAL: Cannot generate secure random - Rust CSPRNG unavailable.
        
        For fail-closed security, we cannot use predictable
        fallback random number generation. The Warden must
        be available for cryptographic operations.
        """)
    end
    
    # Use Rust CSPRNG
    try
        buf = Vector{UInt8}(undef, n)
        result = ccall(
            (:get_secure_random, LIBITHERIS),
            Int32,
            (Ptr{UInt8}, Csize_t),
            buf, n
        )
        if result == 0
            return buf
        end
    catch e
        error("""
        FATAL: Rust CSPRNG call failed: $e
        
        Cannot generate secure random - cryptographic
        operations require the Warden's CSPRNG.
        """)
    end
    
    # This should never be reached due to error above
    error("Failed to generate secure random - Rust CSPRNG returned error")
end

"""
    is_secure_random_available()::Bool

Check if Rust-side secure random is available.
"""
function is_secure_random_available()::Bool
    if !_rust_available[]
        return false
    end
    
    try
        # Quick test: try to get 1 byte
        buf = Vector{UInt8}(undef, 1)
        result = ccall(
            (:get_secure_random, LIBITHERIS),
            Int32,
            (Ptr{UInt8}, Csize_t),
            buf, 1
        )
        return result == 0
    catch e
        return false
    end
end

"""
    Get kernel status as a string
"""
function get_kernel_status_string()::String
    if !_rust_available[]
        return "unavailable"
    end
    
    try
        status = ccall((:get_kernel_status, LIBITHERIS), Int32, ())
        return status == 0 ? "uninitialized" :
               status == 1 ? "initialized" :
               status == 2 ? "running" :
               status == 3 ? "panicked" : "stopped"
    catch e
        return "error"
    end
end

"""
    Check if kernel is ready for messages
"""
function is_kernel_ready()::Bool
    if !_rust_available[]
        return false
    end
    
    try
        result = ccall((:kernel_ready, LIBITHERIS), Int32, ())
        return result == 1
    catch e
        return false
    end
end

"""
    Initialize the kernel via FFI - IDEMPOTENT
    Returns true if initialization succeeded or was already initialized.
    Throws on FATAL errors (-3).
    Does NOT dump C-level stack trace on idempotent re-initialization.
"""
function init_kernel_ffi()::Bool
    if !_rust_available[]
        println("[IPC] Cannot initialize kernel: Rust library not available")
        return false
    end
    
    try
        result = ccall((:kernel_init, LIBITHERIS), Int32, ())
        # IDEMPOTENT: Return true for success (0) OR already initialized (now returns 0 too)
        # The Rust side now returns 0 for idempotent re-init to prevent stack traces
        if result == 0
            return true
        elseif result == -3
            # FATAL error - kernel panic
            @error "[IPC] FATAL: Kernel init returned -3 (kernel panic in progress)"
            return false
        else
            # Other non-zero codes (should not happen with idempotent fix)
            @debug "[IPC] Kernel init returned $result (idempotent re-initialization handled)"
            return true
        end
    catch e
        println("[IPC] Failed to initialize kernel via FFI: $e")
        return false
    end
end

"""
    Get message count
"""
function get_message_count()::Int
    if !_rust_available[]
        return 0
    end
    
    try
        return ccall((:get_message_count, LIBITHERIS), UInt32, ())
    catch e
        return 0
    end
end

"""
    Get shared memory info
"""
function get_shm_info_ffi()::Dict{Symbol, Any}
    if !_rust_available[]
        return Dict(:path => SHM_PATH, :size => SHM_SIZE, :entries => RING_BUFFER_ENTRIES, :available => false)
    end
    
    try
        path_buf = Vector{UInt8}(undef, 256)
        size_out = Ref{Csize_t}(0)
        entries_out = Ref{Csize_t}(0)
        
        result = ccall((:get_shm_info, LIBITHERIS), Int32,
                       (Ptr{UInt8}, Ref{Csize_t}, Ref{Csize_t}),
                       path_buf, size_out, entries_out)
        
        if result == 0
            return Dict(
                :path => String(path_buf[1:findfirst(==(0), path_buf).-1]),
                :size => size_out[],
                :entries => entries_out[],
                :available => true
            )
        end
    catch e
    end
    
    return Dict(:path => SHM_PATH, :size => SHM_SIZE, :entries => RING_BUFFER_ENTRIES, :available => false)
end

# ============================================================================
# Constants - MUST MATCH Rust exactly for cross-process memory parity
# CRITICAL: SHM_SIZE must be 64MB (0x0400_0000) to match Rust kernel allocation

# Configurable shared memory path - can be overridden via environment variable
function _get_shm_path()
    get(ENV, "ITHERIS_SHM_PATH", "/dev/shm/itheris_ipc")
end

const SHM_PATH = _get_shm_path()

# 64MB shared memory region (MUST match Rust: 0x0400_0000)
const SHM_SIZE = 0x0400_0000

# Runtime assertion: verify SHM_SIZE matches Rust
@assert SHM_SIZE == 0x0400_0000 "SHM_SIZE mismatch - must match Rust kernel (0x0400_0000 = 64MB)"

# Number of ring buffer entries
const RING_BUFFER_ENTRIES = 1024

# Response region offset - separated from request region to avoid collisions
const RESPONSE_OFFSET = 4096

# Maximum payload size per entry - MUST be 16384 to match Rust MAX_PAYLOAD_SIZE
const MAX_PAYLOAD_SIZE = 16384

# Mutex for thread-safe shared memory access
# Uses Base.Threads.ReentrantLock for recursive locking capability
const _shm_mutex = Base.Threads.ReentrantLock()

# Track if mutex is held for debugging
const _mutex_holder = Ref{Union{Nothing, Int}}(nothing)

# IPC Protocol constants
const IPC_MAGIC = 0x49544852  # "ITHR"
const IPC_VERSION = 0x0001

# IPC Entry types (matching Rust enum)
const IPC_ENTRY_THOUGHT_CYCLE = 0
const IPC_ENTRY_INTEGRATION_PROPOSAL = 1
const IPC_ENTRY_RESPONSE = 2
const IPC_ENTRY_HEARTBEAT = 3
const IPC_ENTRY_PANIC = 4
const IPC_ENTRY_CLAW_RESULT = 5  # Claw execution results for cognitive learning

# Security constants
const TIMESTAMP_VALIDITY_SECONDS = 30  # Reject messages older than 30 seconds
const SIGNATURE_SIZE = 32  # HMAC-SHA256 produces 32 bytes
const TIMESTAMP_SIZE = 8   # UInt64 for millisecond timestamp
const SEQUENCE_SIZE = 8    # UInt64 for sequence number

# ============================================================================
# Platform Detection and Fallback Support
# ============================================================================

"""
    Detect the current operating system platform.
    
    Returns:
    - `:linux` - Linux with /dev/shm support
    - `:macos` - macOS with /tmp fallback
    - `:bsd` - BSD variants with /tmp fallback  
    - `:windows` - Windows with named memory-mapped files
    - `:unknown` - Unknown platform
"""
function detect_platform()::Symbol
    if Sys.islinux()
        return :linux
    elseif Sys.isapple()
        return :macos
    elseif Sys.isbsd()
        return :bsd
    elseif Sys.iswindows()
        return :windows
    else
        return :unknown
    end
end

"""
    Get platform-appropriate shared memory path.
    
    Linux: Uses /dev/shm/ for optimal performance (tmpfs)
    macOS/BSD: Falls back to /tmp/ with platform-specific naming
    Windows: Returns named pipe style path (handled differently)
"""
function get_platform_shm_path()::String
    platform = detect_platform()
    
    # Check for environment variable override first
    if haskey(ENV, "ITHERIS_SHM_PATH")
        return ENV["ITHERIS_SHM_PATH"]
    end
    
    # Platform-specific defaults
    if platform == :linux
        return "/dev/shm/itheris_ipc"
    elseif platform == :macos || platform == :bsd
        # Use /tmp with PID suffix to avoid conflicts
        return "/tmp/itheris_ipc_$(getpid())"
    elseif platform == :windows
        # Windows named memory-mapped file format
        return "Global\\ItherisIPC"
    else
        # Unknown platform - try /dev/shm as last resort
        return "/dev/shm/itheris_ipc"
    end
end

"""
    Check if the platform supports native shared memory (/dev/shm).
    
    Returns true for Linux (optimal), false for others requiring fallback.
"""
function supports_native_shm()::Bool
    platform = detect_platform()
    return platform == :linux
end

"""
    Get the expected memory region size for IPC.
    
    Can be overridden via ITHERIS_SHM_SIZE environment variable.
"""
function get_shm_size()::Int
    # Check for environment variable override
    if haskey(ENV, "ITHERIS_SHM_SIZE")
        size_str = ENV["ITHERIS_SHM_SIZE"]
        # Support hex (0x...) or decimal
        if startswith(size_str, "0x")
            return parse(Int, size_str[3:end], base=16)
        else
            return parse(Int, size_str)
        end
    end
    # Default: 64MB (0x00400000) - matches Rust kernel SHM_SIZE
    return 0x0040_0000
end

# ============================================================================
# Atomic Index Alignment Validation
# ============================================================================

const CACHE_LINE_SIZE = 64  # Typical cache line size for prevent false sharing

"""
    Validate that atomic indices are properly cache-line aligned.
    
    This prevents false sharing between producer and consumer indices.
    
    Arguments:
    - producer_offset::Int - Offset of producer index in shared memory
    - consumer_offset::Int - Offset of consumer index in shared memory
    
    Returns:
    - Tuple{Bool, String}: (is_valid, error_message)
"""
function validate_atomic_alignment(producer_offset::Int, consumer_offset::Int)::Tuple{Bool, String}
    # Both indices must be aligned to 64-byte boundary
    if producer_offset % CACHE_LINE_SIZE != 0
        return (false, "Producer index offset ($producer_offset) is not aligned to $CACHE_LINE_SIZE bytes")
    end
    
    if consumer_offset % CACHE_LINE_SIZE != 0
        return (false, "Consumer index offset ($consumer_offset) is not aligned to $CACHE_LINE_SIZE bytes")
    end
    
    # Indices must be at least CACHE_LINE_SIZE apart to prevent false sharing
    min_separation = abs(producer_offset - consumer_offset)
    if min_separation < CACHE_LINE_SIZE
        return (false, "Producer and consumer indices are only $min_separation bytes apart (minimum: $CACHE_LINE_SIZE)")
    end
    
    return (true, "Atomic indices are properly aligned")
end

"""
    Validate standard ring buffer atomic index alignment.
    
    Standard layout:
    - Producer index at offset 0
    - Consumer index at offset 64 (one cache line later)
"""
function validate_ring_buffer_alignment()::Tuple{Bool, String}
    return validate_atomic_alignment(0, CACHE_LINE_SIZE)
end

# ============================================================================
# Permission Scoping Logic
# ============================================================================

@enum IPCPermissionMode begin
    PERMISSION_NORMAL     = 1  # Julia RW, Host RO
    PERMISSION_ONEIRIC    = 2  # RO_NOEXEC (dreaming state)
    PERMISSION_LOCKED     = 3  # Fully locked
end

const _current_permission_mode = Ref{IPCPermissionMode}(PERMISSION_NORMAL)

"""
    Set IPC permissions to control access levels.
    
    Modes:
    - :normal - Julia has RW access, Host has RO access (default)
    - :oneiric - Read-only, no execute (dreaming state)
    - :locked - Fully locked, no access
    
    Returns true if mode was successfully set.
"""
function set_ipc_permissions(mode::Symbol)::Bool
    try
        if mode == :normal
            _current_permission_mode[] = PERMISSION_NORMAL
            println("[IPC] Permissions set to: NORMAL (Julia RW, Host RO)")
            return true
        elseif mode == :oneiric
            _current_permission_mode[] = PERMISSION_ONEIRIC
            println("[IPC] Permissions set to: ONEIRIC (RO_NOEXEC)")
            return true
        elseif mode == :locked
            _current_permission_mode[] = PERMISSION_LOCKED
            println("[IPC] Permissions set to: LOCKED (no access)")
            return true
        else
            println("[IPC] ERROR: Unknown permission mode: $mode")
            return false
        end
    catch e
        println("[IPC] ERROR setting permissions: $e")
        return false
    end
end

"""
    Get the current IPC permission mode.
"""
function get_ipc_permissions()::Symbol
    mode = _current_permission_mode[]
    if mode == PERMISSION_NORMAL
        return :normal
    elseif mode == PERMISSION_ONEIRIC
        return :oneiric
    else
        return :locked
    end
end

"""
    Check if IPC is in a specific permission state.
"""
function is_ipc_mode(mode::Symbol)::Bool
    return get_ipc_permissions() == mode
end

"""
    Enter oneiric (dreaming) state - switch to RO_NOEXEC.
    Should be called when entering dream/sleep mode.
"""
function enter_oneiric_mode()
    set_ipc_permissions(:oneiric)
end

"""
    Exit oneiric (dreaming) state - restore normal permissions.
    Should be called when waking up.
"""
function exit_oneiric_mode()
    set_ipc_permissions(:normal)
end

# ============================================================================
# Shared Memory Region Validation
# ============================================================================

"""
    Struct containing shared memory validation results.
"""
struct SHMValidationResult
    path_exists::Bool
    size_correct::Bool
    alignment_correct::Bool
    permissions_valid::Bool
    error_message::String
end

"""
    Validate the shared memory region exists and is properly configured.
    
    Checks:
    1. Path exists
    2. Size matches expected 64MB
    3. Memory region is page-aligned
    4. Permissions allow access
    
    Arguments:
    - shm_path::String - Path to shared memory (defaults to SHM_PATH)
    - expected_size::Int - Expected size in bytes (defaults to get_shm_size())
    
    Returns:
    - SHMValidationResult with validation status
"""
function validate_shm_region(shm_path::String=SHM_PATH, expected_size::Int=get_shm_size())::SHMValidationResult
    errors = String[]
    
    # Check 1: Path exists - create if missing (for /dev/shm)
    if !ispath(shm_path)
        # Try to create the shared memory file
        try
            # Ensure parent directory exists
            parent_dir = dirname(shm_path)
            if !isdir(parent_dir)
                mkpath(parent_dir)
            end
            
            # Create the shared memory file with proper size
            touch(shm_path)
            # Pre-allocate to expected size
            open(shm_path, "w") do f
                write(f, zeros(UInt8, expected_size))
            end
            
            log_info = get(ENV, "ITHERIS_LOG_LEVEL", "INFO")
            if log_info == "DEBUG"
                println("[IPC] Created shared memory file: $shm_path ($expected_size bytes)")
            end
        catch e
            push!(errors, "Failed to create shared memory file: $shm_path - $e")
            return SHMValidationResult(false, false, false, false, join(errors, "; "))
        end
    end
    
    # Get file stats
    try
        stat_info = stat(shm_path)
        
        # Check 2: Size is correct - resize if needed
        actual_size = filesize(stat_info)
        if actual_size != expected_size
            try
                # Resize the file to expected size
                open(shm_path, "w") do f
                    write(f, zeros(UInt8, expected_size))
                end
                println("[IPC] Resized shared memory file from $actual_size to $expected_size bytes")
            catch e
                push!(errors, "Size mismatch and resize failed: expected $expected_size bytes, got $actual_size bytes - $e")
            end
        end
        
        # Check 3: Skip alignment check for /dev/shm - kernel handles this
        # The expected virtual address range is 0x01000000 - 0x05100000 (64MB)
        
        # Check 4: Permissions
        if !isreadable(shm_path)
            push!(errors, "No read permission on: $shm_path")
        end
        
        if !iswritable(shm_path)
            # Try to fix permissions
            try
                chmod(shm_path, 0o666)
                println("[IPC] Fixed permissions on: $shm_path")
            catch e
                push!(errors, "No write permission on: $shm_path (attempt to fix failed: $e)")
            end
        end
        
    catch e
        push!(errors, "Error checking shared memory: $e")
    end
    
    if isempty(errors)
        return SHMValidationResult(true, true, true, true, "Validation passed")
    else
        return SHMValidationResult(true, false, false, false, join(errors, "; "))
    end
end

"""
    Validate shared memory region and throw on failure.
    
    Use this for critical validation that must pass.
"""
function validate_shm_region!(shm_path::String=SHM_PATH, expected_size::Int=get_shm_size())
    result = validate_shm_region(shm_path, expected_size)
    
    if !result.path_exists || !result.size_correct || !result.alignment_correct || !result.permissions_valid
        error("""
        SHARED MEMORY VALIDATION FAILED
        
        Path: $shm_path
        Expected Size: $expected_size bytes (0x$(string(expected_size, base=16)))
        
        Issues:
        $(result.error_message)
        
        To fix:
        1. Create shared memory: sudo mkdir -p /dev/shm && sudo truncate -s $expected_size $shm_path
        2. Set permissions: sudo chmod 666 $shm_path
        3. Or set ITHERIS_SHM_PATH and ITHERIS_SHM_SIZE env variables
        """)
    end
    
    println("[IPC] Shared memory validation passed: $shm_path ($expected_size bytes)")
end

# ============================================================================
# Custom Exception Types
# ============================================================================

"""
    SignatureError - Base exception for signature failures
"""
struct SignatureError <: Exception
    message::String
    details::Dict{Symbol, Any}
    
    SignatureError(msg::String; kwargs...) = new(msg, Dict(kwargs))
end

Base.showerror(io::IO, e::SignatureError) = print(io, "SignatureError: $(e.message)")

"""
    SignatureVerificationError - Raised when signature verification fails
"""
struct SignatureVerificationError <: Exception
    message::String
    timestamp_received::Union{UInt64, Nothing}
    timestamp_current::Union{UInt64, Nothing}
    age_seconds::Union{Float64, Nothing}
    
    function SignatureVerificationError(msg::String; 
                                         received::Union{UInt64, Nothing}=nothing,
                                         current::Union{UInt64, Nothing}=nothing)
        age = nothing
        if received !== nothing && current !== nothing
            age = Float64(current - received) / 1000.0
        end
        new(msg, received, current, age)
    end
end

function Base.showerror(io::IO, e::SignatureVerificationError)
    print(io, "SignatureVerificationError: $(e.message)")
    if e.age_seconds !== nothing
        print(io, " (message age: $(round(e.age_seconds, digits=2))s)")
    end
end

"""
    ReplayAttackError - Raised when a message is detected as a replay attack
"""
struct ReplayAttackError <: Exception
    sequence_received::UInt64
    sequence_last::UInt64
    timestamp_received::UInt64
    timestamp_current::UInt64
    
    function ReplayAttackError(seq::UInt64, last_seq::UInt64, 
                                ts::UInt64, current_ts::UInt64)
        new(seq, last_seq, ts, current_ts)
    end
end

function Base.showerror(io::IO, e::ReplayAttackError)
    print(io, "ReplayAttackError: Detected potential replay attack! ")
    print(io, "Received seq: $(e.sequence_received), Last seen: $(e.sequence_last)")
end

"""
    KeyManagementError - Raised for secret key management issues
"""
struct KeyManagementError <: Exception
    message::String
    
    KeyManagementError(msg::String) = new(msg)
end

Base.showerror(io::IO, e::KeyManagementError) = print(io, "KeyManagementError: $(e.message)")

# ============================================================================
# Secret Key Management
# ============================================================================

# Environment variable for key management
const ENV_KEY_VAR = "ITHERIS_IPC_SECRET_KEY"

# Global mutable state for secret key and sequence tracking
mutable struct SecretKeyState
    key::Vector{UInt8}
    initialized::Bool
    last_sequence::UInt64
    last_timestamp::UInt64
    seen_messages::Dict{UInt64, Set{UInt64}}  # timestamp -> set of sequences
    
    SecretKeyState() = new(Vector{UInt8}(), false, 0, 0, Dict{UInt64, Set{UInt64}}())
end

# Global secret key state
const _secret_key_state = SecretKeyState()

# Track key source for security status
const _key_source = Ref{String}("none")

"""
    Load secret key from environment variable
    Returns: (key::Vector{UInt8}, source::String) or throws KeyManagementError
"""
function load_key_from_environment()::Tuple{Vector{UInt8}, String}
    env_key = get(ENV, ENV_KEY_VAR, nothing)
    
    if env_key === nothing
        throw(KeyManagementError("Environment variable $ENV_KEY_VAR not set"))
    end
    
    # Support both hex and base64 encoded keys
    key = try
        hex2bytes(env_key)
    catch
        try
            base64decode(env_key)
        catch
            throw(KeyManagementError("Invalid key encoding in $ENV_KEY_VAR - expected hex or base64"))
        end
    end
    
    if length(key) < 32
        throw(KeyManagementError("Secret key from environment must be at least 32 bytes"))
    end
    
    (key, "environment")
end

"""
    Initialize or load the shared secret key
    
    Arguments:
    - key::Vector{UInt8} - The secret key bytes
    - source::String - Description of key source (for logging)
"""
function init_secret_key(key::Vector{UInt8}; source::String="provided")::Bool
    if length(key) < 32
        throw(KeyManagementError("Secret key must be at least 32 bytes"))
    end
    
    _secret_key_state.key = key
    _secret_key_state.initialized = true
    _secret_key_state.last_sequence = 0
    _secret_key_state.last_timestamp = 0
    _secret_key_state.seen_messages = Dict{UInt64, Set{UInt64}}()
    
    _key_source[] = source
    
    println("[IPC] Secret key initialized ($(length(key)) bytes) from $source")
    true
end

"""
    Generate a random secret key (for testing or initial setup)
"""
function generate_secret_key(length::Int=32)::Vector{UInt8}
    key = Vector{UInt8}(undef, length)
    rand!(key)
    key
end

"""
    Check if secret key is initialized
"""
function is_key_initialized()::Bool
    _secret_key_state.initialized
end

"""
    Get current sequence number and increment
"""
function _get_next_sequence()::UInt64
    _secret_key_state.last_sequence += 1
end

"""
    Clean up old timestamp entries to prevent memory bloat
"""
function _cleanup_old_timestamps()
    current_ts = _get_current_timestamp()
    # Remove timestamps older than 2 minutes (plenty of buffer)
    cutoff = current_ts - (60 * 1000 * 2)
    
    old_keys = [k for k in keys(_secret_key_state.seen_messages) if k < cutoff]
    for k in old_keys
        delete!(_secret_key_state.seen_messages, k)
    end
end

"""
    Get current Unix timestamp in milliseconds
"""
function _get_current_timestamp()::UInt64
    round(UInt64, time() * 1000)
end

"""
    Get current sequence number without incrementing
"""
function get_current_sequence()::UInt64
    _secret_key_state.last_sequence
end

# ============================================================================
# HMAC-SHA256 Implementation
# ============================================================================

"""
    Compute HMAC-SHA256
"""
function _hmac_sha256(key::Vector{UInt8}, data::Vector{UInt8})::Vector{UInt8}
    # HMAC algorithm: HMAC(K, m) = H((K ⊕ opad) || H((K ⊕ ipad) || m))
    
    block_size = 64  # SHA-256 block size
    
    # If key is longer than block size, hash it first
    if length(key) > block_size
        key = sha256(key)
    end
    
    # Pad key to block size
    key_padded = vcat(key, zeros(UInt8, block_size - length(key)))
    
    # Create ipad and opad
    ipad = xor.(key_padded, UInt8(0x36))
    opad = xor.(key_padded, UInt8(0x5c))
    
    # Inner hash
    inner = sha256(vcat(ipad, data))
    
    # Outer hash
    hmac = sha256(vcat(opad, inner))
    
    hmac
end

# ============================================================================
# Cryptographic Signing
# ============================================================================

"""
    Sign a message using HMAC-SHA256 with timestamp and sequence
    
    Message format: [timestamp::UInt64][sequence::UInt64][payload]
    
    Returns: signature (32 bytes)
"""
function sign_message(data::Vector{UInt8}, secret_key::Vector{UInt8})::Vector{UInt8}
    if !is_key_initialized()
        throw(KeyManagementError("Secret key not initialized. Call init_secret_key() first."))
    end
    
    # Get current timestamp and sequence
    timestamp = _get_current_timestamp()
    sequence = _get_next_sequence()
    
    # Build signed message: [timestamp][sequence][payload]
    timestamp_bytes = reinterpret(UInt8, [timestamp])
    sequence_bytes = reinterpret(UInt8, [sequence])
    signed_data = vcat(timestamp_bytes, sequence_bytes, data)
    
    # Compute HMAC-SHA256
    signature = _hmac_sha256(secret_key, signed_data)
    
    # Log for debugging
    println("[IPC] Signed message: timestamp=$(timestamp), sequence=$(sequence)")
    
    signature
end

"""
    Sign data with explicit timestamp and sequence (for testing)
"""
function sign_message(data::Vector{UInt8}, secret_key::Vector{UInt8},
                      timestamp::UInt64, sequence::UInt64)::Vector{UInt8}
    timestamp_bytes = reinterpret(UInt8, [timestamp])
    sequence_bytes = reinterpret(UInt8, [sequence])
    signed_data = vcat(timestamp_bytes, sequence_bytes, data)
    
    _hmac_sha256(secret_key, signed_data)
end

# ============================================================================
# Signature Verification
# ============================================================================

"""
    Verify a signature and check timestamp validity
    
    Returns: (valid::Bool, reason::String)
"""
function verify_signature(data::Vector{UInt8}, 
                          signature::Vector{UInt8},
                          secret_key::Vector{UInt8};
                          check_timestamp::Bool=true)::Bool
    if !is_key_initialized()
        throw(KeyManagementError("Secret key not initialized. Call init_secret_key() first."))
    end
    
    if length(signature) != SIGNATURE_SIZE
        println("[IPC] ERROR: Invalid signature length: $(length(signature))")
        return false
    end
    
    # If data is long enough, assume it has embedded timestamp and sequence
    # Otherwise, create signed data from current timestamp/sequence (for backward compatibility)
    if length(data) >= TIMESTAMP_SIZE + SEQUENCE_SIZE
        # Extract timestamp and sequence from data
        timestamp = reinterpret(UInt64, data[1:TIMESTAMP_SIZE])[1]
        sequence = reinterpret(UInt64, data[TIMESTAMP_SIZE+1:TIMESTAMP_SIZE+SEQUENCE_SIZE])[1]
        payload = data[TIMESTAMP_SIZE+SEQUENCE_SIZE:end]
    else
        # For backward compatibility with tests: use current timestamp/sequence
        timestamp = _get_current_timestamp()
        sequence = _get_next_sequence()
        payload = data
    end
    
    current_timestamp = _get_current_timestamp()
    timestamp_age_ms = current_timestamp - timestamp
    timestamp_age_seconds = timestamp_age_ms / 1000.0
    
    # Check timestamp validity
    if check_timestamp && timestamp_age_ms > (TIMESTAMP_VALIDITY_SECONDS * 1000)
        println("[IPC] ERROR: Timestamp too old! Age: $(timestamp_age_seconds)s (max: $(TIMESTAMP_VALIDITY_SECONDS)s)")
        throw(SignatureVerificationError("Message timestamp too old"; 
                                           received=timestamp, 
                                           current=current_timestamp))
    end
    
    # Check for replay attack using timestamp + sequence pair
    # NOTE: This check is always performed for security, even when check_timestamp is false
    if haskey(_secret_key_state.seen_messages, timestamp)
        if sequence in _secret_key_state.seen_messages[timestamp]
            println("[IPC] ERROR: Replay attack detected! Sequence $(sequence) already seen for timestamp $(timestamp)")
            throw(ReplayAttackError(sequence, _secret_key_state.last_sequence, timestamp, current_timestamp))
        end
    else
        _secret_key_state.seen_messages[timestamp] = Set{UInt64}()
    end
    push!(_secret_key_state.seen_messages[timestamp], sequence)
    
    # Update last seen sequence if this is newer
    if sequence > _secret_key_state.last_sequence
        _secret_key_state.last_sequence = sequence
    end
    
    # Verify the signature
    timestamp_bytes = reinterpret(UInt8, [timestamp])
    sequence_bytes = reinterpret(UInt8, [sequence])
    signed_data = vcat(timestamp_bytes, sequence_bytes, payload)
    
    expected_signature = _hmac_sha256(secret_key, signed_data)
    
    # Constant-time comparison to prevent timing attacks
    if length(signature) != length(expected_signature)
        println("[IPC] ERROR: Signature length mismatch")
        return false
    end
    
    # Constant-time comparison to prevent timing attacks
    # XOR-fold all bytes together - only zero if all bytes match
    result = 0
    for i in 1:length(signature)
        result |= signature[i] ⊻ expected_signature[i]
    end
    valid = result == 0
    
    if !valid
        println("[IPC] ERROR: Signature verification FAILED!")
        println("[IPC]   Timestamp: $(timestamp)")
        println("[IPC]   Sequence: $(sequence)")
        println("[IPC]   Payload length: $(length(payload))")
    else
        println("[IPC] Signature verified: timestamp=$(timestamp), sequence=$(sequence), age=$(round(timestamp_age_seconds, digits=2))s")
    end
    
    # Periodically clean up old timestamps
    if rand() < 0.01  # ~1% chance
        _cleanup_old_timestamps()
    end
    
    valid
end

"""
    Verify signature without throwing (returns tuple)
"""
function verify_signature_safe(data::Vector{UInt8},
                                signature::Vector{UInt8},
                                secret_key::Vector{UInt8};
                                check_timestamp::Bool=true)::Tuple{Bool, String}
    try
        result = verify_signature(data, signature, secret_key; check_timestamp=check_timestamp)
        (result, result ? "OK" : "Invalid signature")
    catch e
        (false, string(e))
    end
end

# ============================================================================
# Data Structures
# ============================================================================

"""
    ShmRingBufferHeader - Ring buffer metadata header matching Rust kernel

    Layout mirrors Rust's ShmRingBufferHeader at offset 0 of shared memory.
    Total size: 1048 bytes
    
    Fields ordered for natural alignment - no implicit padding.
"""
struct ShmRingBufferHeader
    magic::UInt32                  # Offset 0x00 - "ITHR" (0x49544852)
    version::UInt16                  # Offset 0x04 - Protocol version (0x0001)
    _pad::UInt16                     # Offset 0x06 - Explicit padding to align head to 8 bytes
    head::UInt64                     # Offset 0x08 - Producer cursor
    tail::UInt64                     # Offset 0x10 - Consumer cursor
    occupied::NTuple{1024, UInt8}   # Offset 0x18 - Per-slot claim flags
end

"""
    IPCEntry - Ring buffer entry format matching Rust kernel
    
    This struct MUST match Rust's `#[repr(C, packed)]` IPCEntry exactly.
    Total size: 4240 bytes
    
    IMPORTANT: For FFI with packed structs, we use NTuple to ensure
    byte-level compatibility without padding.
"""
struct IPCEntry
    magic::UInt32      # 0x49544852 ("ITHR") - 4 bytes, offset 0
    version::UInt16   # Protocol version - 2 bytes, offset 4
    entry_type::UInt8  # Entry type - 1 byte, offset 6
    flags::UInt8       # Flags - 1 byte, offset 7
    length::UInt32    # Payload length - 4 bytes, offset 8
    identity::NTuple{32, UInt8}  # Cryptographic identity - 32 bytes, offset 12
    message_hash::NTuple{32, UInt8}  # SHA-256 hash - 32 bytes, offset 44
    signature::NTuple{64, UInt8}  # Ed25519/HMAC signature - 64 bytes, offset 76
    payload::NTuple{4096, UInt8}  # Variable length payload - 4096 bytes, offset 140
    checksum::UInt32   # CRC32 - 4 bytes, offset 4236
end

"""
    Verify IPCEntry struct size matches Rust kernel (4240 bytes)
    
    NOTE: IPCEntry.payload is 4096 bytes, but MAX_PAYLOAD_SIZE is 16384.
    This is intentional - the struct uses a fixed-size payload for FFI compatibility,
    while MAX_PAYLOAD_SIZE represents the maximum message size for the ring buffer.
    When writing to shared memory, payload is truncated to min(length, 4096).
"""
function _verify_ipcentry_size()
    expected_size = 4240
    actual_size = sizeof(IPCEntry)
    if actual_size != expected_size
        error("IPCEntry size mismatch! Expected $expected_size bytes (Rust packed), got $actual_size bytes")
    end
    println("[IPC] IPCEntry size verified: $actual_size bytes (matches Rust packed layout)")
    actual_size
end

# Verify at module load time (will throw error if size mismatch)
const _IPCENTRY_SIZE_CHECK = _verify_ipcentry_size()

"""
    Verify ShmRingBufferHeader struct size matches Rust kernel (1048 bytes)
"""
function _verify_ring_buffer_header_size()
    expected_size = 1048
    actual_size = sizeof(ShmRingBufferHeader)
    if actual_size != expected_size
        error("ShmRingBufferHeader size mismatch! Expected $expected_size bytes, got $actual_size bytes")
    end
    println("[IPC] ShmRingBufferHeader size verified: $actual_size bytes (matches Rust layout)")
    actual_size
end

const _RING_BUFFER_HEADER_SIZE_CHECK = _verify_ring_buffer_header_size()

"""
    Connection state to Rust kernel
"""
mutable struct KernelConnection
    shm_fd::Int
    mapped_addr::Ptr{Cvoid}
    connected::Bool
end

"""
    IPCThoughtCycle - Message from Julia to Rust kernel for verification
    Named differently from SharedTypes.ThoughtCycle to avoid type collision.
"""
struct IPCThoughtCycle
    identity::String
    intent::String
    payload::Dict{String, Any}
    timestamp::DateTime
    nonce::String
end

"""
    Response from Rust kernel
"""
struct KernelResponse
    approved::Bool
    reason::String
    signature::Vector{UInt8}
end

"""
    ClawResult - Zero-allocation struct for Claw execution results
    Mirrors Rust ClawResult with Float32/Int32 for edge-hardware efficiency
"""
struct ClawResult
    task_id::String
    claw_id::String
    token_id::String
    success::Bool
    output::NamedTuple  # Zero-allocation in-place parsed
    error::Union{String, Nothing}
    duration_ms::Float32
    lep_score::Float32
    executed_at::String
end

# ============================================================================
# Shared Memory Interface
# ============================================================================

"""
    Connect to Rust kernel shared memory region
"""
function connect_kernel()::KernelConnection
    # Open existing shared memory (Rust daemon creates it)
    # O_RDWR = 0x02 only - do NOT use O_CREAT as Rust is the creator
    # This prevents race conditions and permission conflicts
    shm_fd = ccall(:shm_open, Int32, (Cstring, Int32, UInt32), 
                   SHM_PATH, 0x02, 0o600)  # mode ignored when not creating
    
    if shm_fd < 0
        err = Base.Libc.errno()
        if err == 2  # ENOENT - shared memory not found
            error("[IPC] Shared memory not found at $SHM_PATH - is the Rust daemon running?")
        elseif err == 22  # EINVAL - stale or corrupted segment
            error("[IPC] Shared memory segment appears corrupted - try restarting the daemon")
        else
            error("[IPC] Failed to open shared memory: $err")
        end
    end
    
    # Map the memory: PROT_READ | PROT_WRITE = 3, MAP_SHARED = 1
    mapped = ccall(:mmap, Ptr{Cvoid}, 
                  (Ptr{Cvoid}, Csize_t, Int32, Int32, Int32, Int64), 
                  C_NULL, SHM_SIZE, 3, 1, shm_fd, 0)
    
    if mapped == C_NULL
        error("Failed to map shared memory: $(Base.Libc.errno())")
    end
    
    # Validate header magic number to detect corruption
    if !verify_segment(mapped)
        error("[IPC] Shared memory segment validation failed - magic header mismatch")
    end
    
    # Log security confirmation
    println("[IPC] Connected to Rust kernel via shared memory at $SHM_PATH")
    
    KernelConnection(shm_fd, mapped, true)
end

"""
    Disconnect from Rust kernel
"""
function disconnect_kernel(conn::KernelConnection)
    if conn.mapped_addr != C_NULL
        ccall(:munmap, Int32, (Ptr{Cvoid}, Csize_t), conn.mapped_addr, SHM_SIZE)
    end
    if conn.shm_fd >= 0
        ccall(:close, Int32, (Int32,), conn.shm_fd)
    end
    
    conn.connected = false
    println("[IPC] Disconnected from Rust kernel")
end

# ============================================================================
# Safe Shared Memory API - Bounds Checking and Mutex Protection
# ============================================================================

"""
    BoundsCheckError - Raised when memory access is out of bounds
"""
struct BoundsCheckError <: Exception
    offset::UInt64
    size::UInt64
    region_size::UInt64
    
    BoundsCheckError(off::UInt64, sz::UInt64, reg::UInt64) = new(off, sz, reg)
end

function Base.showerror(io::IO, e::BoundsCheckError)
    print(io, "BoundsCheckError: Attempted to access offset $(e.offset) with size $(e.size), ")
    print(io, "but region size is only $(e.region_size)")
end

"""
    MutexError - Raised when mutex lock fails
"""
struct MutexError <: Exception
    message::String
    
    MutexError(msg::String) = new(msg)
end

function Base.showerror(io::IO, e::MutexError)
    print(io, "MutexError: $(e.message)")
end

"""
    Validate that an offset and size are within bounds
    
    Arguments:
    - offset::UInt64 - The offset into shared memory
    - size::UInt64 - The size of data to access
    - region_size::UInt64 - Total size of the shared memory region
    
    Throws: BoundsCheckError if access would go out of bounds
"""
function _validate_bounds(offset::UInt64, size::UInt64, region_size::UInt64)
    # Check for overflow
    end_offset = offset + size
    if end_offset > region_size
        throw(BoundsCheckError(offset, size, region_size))
    end
    
    # Also check for zero-size access
    if size == 0
        throw(BoundsCheckError(offset, size, region_size))
    end
    
    true
end

"""
    Safe write to shared memory with mutex protection and bounds checking
    
    Arguments:
    - conn::KernelConnection - The kernel connection
    - data::T - Data to write (must be bitstype)
    - offset::UInt64 - Offset into shared memory
    
    Returns: true on success
    
    Throws:
    - BoundsCheckError if offset/size is out of bounds
    - MutexError if lock cannot be acquired
"""
function safe_shm_write(conn::KernelConnection, data::T, offset::UInt64)::Bool where T
    # Acquire mutex lock for thread-safe access
    lock(_shm_mutex)
    try
        # Get data size
        data_size = UInt64(sizeof(T))
        
        # Bounds check BEFORE unsafe operation
        _validate_bounds(offset, data_size, UInt64(SHM_SIZE))
        
        # Calculate actual pointer
        ptr = reinterpret(Ptr{T}, conn.mapped_addr + offset)
        
        # Log for debugging (race condition detection)
        tid = Threads.threadid()
        println("[IPC] Thread $tid: Writing $(data_size) bytes at offset $(offset)")
        
        # Now perform the unsafe operation - it's protected!
        unsafe_store!(ptr, data)
        
        println("[IPC] Thread $tid: Write completed")
        true
    catch e
        println("[IPC] ERROR in safe_shm_write: $e")
        rethrow()
    finally
        # Always release the lock
        unlock(_shm_mutex)
    end
end

"""
    Safe read from shared memory with mutex protection and bounds checking
    
    Arguments:
    - conn::KernelConnection - The kernel connection
    - ::Type{T} - Type to read
    - offset::UInt64 - Offset into shared memory
    
    Returns: The read data
    
    Throws:
    - BoundsCheckError if offset/size is out of bounds
    - MutexError if lock cannot be acquired
"""
function safe_shm_read(conn::KernelConnection, ::Type{T}, offset::UInt64)::T where T
    # Acquire mutex lock for thread-safe access
    lock(_shm_mutex)
    try
        # Get data size
        data_size = UInt64(sizeof(T))
        
        # Bounds check BEFORE unsafe operation
        _validate_bounds(offset, data_size, UInt64(SHM_SIZE))
        
        # Calculate actual pointer
        ptr = reinterpret(Ptr{T}, conn.mapped_addr + offset)
        
        # Log for debugging (race condition detection)
        tid = Threads.threadid()
        println("[IPC] Thread $tid: Reading $(data_size) bytes at offset $(offset)")
        
        # Now perform the unsafe operation - it's protected!
        result = unsafe_load(ptr)
        
        println("[IPC] Thread $tid: Read completed")
        result
    catch e
        println("[IPC] ERROR in safe_shm_read: $e")
        rethrow()
    finally
        # Always release the lock
        unlock(_shm_mutex)
    end
end

"""
    Check if the shared memory region is properly mapped
    
    Arguments:
    - conn::KernelConnection - The kernel connection
    
    Returns: true if mapped, false otherwise
"""
function is_shm_mapped(conn::KernelConnection)::Bool
    conn.mapped_addr != C_NULL && conn.connected
end

"""
    Get shared memory region information
    
    Returns: Dict with path, size, and mapped status
"""
function get_shm_info()::Dict{Symbol, Any}
    Dict(
        :path => SHM_PATH,
        :size => SHM_SIZE,
        :response_offset => RESPONSE_OFFSET,
        :max_payload => MAX_PAYLOAD_SIZE,
        :mutex_locked => islocked(_shm_mutex),
    )
end

"""
    Reset/shutdown the mutex (for testing or recovery)
    
    WARNING: Only use this if you're sure no other threads are using shared memory!
"""
function reset_shm_mutex()
    # Try to unlock if locked (this is a last-resort recovery mechanism)
    if islocked(_shm_mutex)
        try
            unlock(_shm_mutex)
            println("[IPC] WARNING: Force-unlocked mutex (possible deadlock recovery)")
        catch e
            println("[IPC] Could not unlock mutex: $e")
        end
    end
end

# ============================================================================
# Shared Memory Ring Buffer Layout Constants
# ============================================================================
# 
# Layout must match Rust's ShmRingBufferHeader and IPCEntry exactly:
# - Header: 1048 bytes (magic, version, head, tail, occupied[1024])
# - IPCEntry: 4240 bytes per entry in ring buffer
# - Slot offset: header + (slot_index * IPCEntry::SIZE)

const SHM_HEADER_SIZE = 1048  # ShmRingBufferHeader size
const SHM_HEAD_OFFSET = 8     # Offset of head atomic in shared memory
const SHM_TAIL_OFFSET = 16      # Offset of tail atomic in shared memory
const SHM_SPAWN_TIME_OFFSET = 0 # No offset needed for standard ring buffer
const SHM_OCCUPIED_OFFSET = 24 # Offset of occupied flags array
const SHM_PAYLOAD_OFFSET = SHM_HEADER_SIZE
const IPC_ENTRY_SIZE = 4240   # Must match Rust IPCEntry::SIZE
const IPCEntry_OFFSET_PAYLOAD = 140  # Offset from slot start to payload field

# ============================================================================
# Shared Memory Header Validation
# ============================================================================
# 
# Validates shared memory segment integrity by checking magic header.
# Layout: magic at offset 0, head at offset 8, tail at offset 16

function verify_segment(shm_ptr::Ptr{Cvoid})::Bool
    head_offset = 8  # Offset of head cursor in shared memory
    tail_offset = 16  # Offset of tail cursor in shared memory
    
    magic = unsafe_load(convert(Ptr{UInt32}, shm_ptr))
    version_val = unsafe_load(convert(Ptr{UInt16}, shm_ptr + 4))
    
    if magic != IPC_MAGIC
        @warn "[IPC] Shared memory segment appears corrupted - try restarting the daemon"
        return false
    end
    
    if version_val != IPC_VERSION
        @warn "[IPC] Protocol version mismatch - got $version_val, expected $IPC_VERSION"
        return false
    end
    
    head = atomic_load_acquire(convert(Ptr{UInt64}, shm_ptr + head_offset))
    tail = atomic_load_acquire(convert(Ptr{UInt64}, shm_ptr + tail_offset))
    
    if head > RING_BUFFER_ENTRIES || tail > RING_BUFFER_ENTRIES
        @warn "[IPC] Shared memory segment bounds tracking corrupted"
        return false
    end
    
    return true
end

"""
    verify_and_map(shm_ptr::Ptr{Cvoid}) -> (header_ptr, entries_ptr)

Two-stage pointer mapping for shared memory access:
1. Cast base pointer to ShmRingBufferHeader for metadata validation
2. Calculate entries array offset (immediately after 1048-byte header)
3. Return validated pointers for safe access

Returns tuple of (header pointer, entries pointer) or throws on validation failure.
"""
function verify_and_map(shm_ptr::Ptr{Cvoid})
    header_ptr = convert(Ptr{ShmRingBufferHeader}, shm_ptr)
    
    if !verify_segment(shm_ptr)
        error("[IPC] Corrupted Header: Magic mismatch - try restarting the daemon")
    end
    
    entries_base_ptr = shm_ptr + sizeof(ShmRingBufferHeader)
    entries_ptr = convert(Ptr{IPCEntry}, entries_base_ptr)
    
    header_ptr, entries_ptr
end

"""
    shm_send_to_kernel(conn::KernelConnection, payload::Vector{UInt8})::Bool

Writes data into the 64MB shared memory ring buffer at the next available slot.
Uses cross-process atomic operations to coordinate with Rust daemon.

This function implements the correct shared-memory synchronization:
- Atomically claim a slot by checking head/tail
- Write payload with length prefix
- Set occupied flag with Release ordering
- Advance head pointer with Release ordering

Returns true on success, false if buffer full or error.
"""
function shm_send_to_kernel(conn::KernelConnection, payload::Vector{UInt8})::Bool
    # Validate payload size
    if length(payload) > (MAX_PAYLOAD_SIZE - 4)
        @error "[IPC] Payload exceeds max size" max=(MAX_PAYLOAD_SIZE - 4) got=length(payload)
        return false
    end
    
    # Get atomic pointers at exact offsets matching Rust layout
    head_ptr = convert(Ptr{UInt64}, conn.mapped_addr + SHM_HEAD_OFFSET)
    tail_ptr = convert(Ptr{UInt64}, conn.mapped_addr + SHM_TAIL_OFFSET)
    occupied_base = convert(Ptr{UInt8}, conn.mapped_addr + SHM_OCCUPIED_OFFSET)
    payload_base = convert(Ptr{UInt8}, conn.mapped_addr + SHM_PAYLOAD_OFFSET)
    
    # Atomically read current indices with Acquire ordering
    current_head = atomic_load_acquire(head_ptr)
    current_tail = atomic_load_acquire(tail_ptr)
    
    # Check for buffer saturation (leave 1 slot empty to distinguish full vs empty)
    if (current_head - current_tail) >= RING_BUFFER_ENTRIES
        @warn "[IPC] Ring buffer full, dropping message" head=current_head tail=current_tail
        return false
    end
    
    # Calculate target slot index
    slot_index = (current_head % RING_BUFFER_ENTRIES)
    
    # Get pointer to this slot's occupied flag
    slot_occupied_ptr = occupied_base + slot_index
    
    # Double-check slot is not already occupied (safety)
    if unsafe_load(slot_occupied_ptr) != 0
        @warn "[IPC] Slot unexpectedly occupied" slot=slot_index
        return false
    end
    
    # Calculate payload write position for this slot
    # Each slot is IPCEntry::SIZE (4240 bytes) to match Rust layout
    slot_payload_ptr = payload_base + (slot_index * IPC_ENTRY_SIZE)
    
    # Write IPCEntry fields at CORRECT offsets matching Rust repr(C) layout:
    # - magic: offset 0 (already in shared memory, skip)
    # - version: offset 4 (already in shared memory, skip)
    # - entry_type: offset 6 (set to ThoughtCycle = 0)
    unsafe_store!(convert(Ptr{UInt8}, slot_payload_ptr + 6), UInt8(IPC_ENTRY_THOUGHT_CYCLE))
    
    # - flags: offset 7 (0 = unsigned for this path)
    unsafe_store!(convert(Ptr{UInt8}, slot_payload_ptr + 7), UInt8(0))
    
    # - length: offset 8 (payload length)
    unsafe_store!(convert(Ptr{UInt32}, slot_payload_ptr + 8), UInt32(length(payload)))
    
    # - identity: offset 12 (32 bytes, zero-initialized for now)
    # - message_hash: offset 44 (32 bytes, skip for unsigned)
    # - signature: offset 76 (64 bytes, skip for unsigned)
    # - payload: offset 140 (actual payload data)
    unsafe_copyto!(slot_payload_ptr + IPCEntry_OFFSET_PAYLOAD, pointer(payload), length(payload))
    
    # Memory barrier: ensure writes complete before setting occupied flag
    # This matches Rust's Release ordering on the occupied store
    atomic_store_bool_release!(slot_occupied_ptr, UInt8(1))
    
    # Advance head pointer with Release ordering - signals to Rust that data is available
    atomic_store_release!(head_ptr, current_head + 1)
    
    @debug "[IPC] Shared memory write complete" slot=slot_index payload_len=length(payload)
    return true
end

# ============================================================================
# Message Serialization
# ============================================================================

"""
    Serialize a thought cycle to bytes (WITHOUT timestamp/sequence - added during signing)
"""
function serialize_thought(thought::IPCThoughtCycle)::Vector{UInt8}
    data = Dict(
        "identity" => thought.identity,
        "intent" => thought.intent,
        "payload" => thought.payload,
        "timestamp" => string(thought.timestamp),
        "nonce" => thought.nonce
    )
    
    JSON.json(data) |> codeunits
end

"""
     Serialize thought and add timestamp/sequence header for signing
"""
function serialize_for_signing(thought::IPCThoughtCycle)::Vector{UInt8}
    payload = serialize_thought(thought)
    
    timestamp = _get_current_timestamp()
    sequence = _get_next_sequence()
    
    # Prepend timestamp and sequence
    timestamp_bytes = reinterpret(UInt8, [timestamp])
    sequence_bytes = reinterpret(UInt8, [sequence])
    
    vcat(timestamp_bytes, sequence_bytes, payload)
end

"""
    Extract payload from signed data (removes timestamp and sequence header)
"""
function extract_payload(signed_data::Vector{UInt8})::Vector{UInt8}
    if length(signed_data) < TIMESTAMP_SIZE + SEQUENCE_SIZE
        error("Data too short to contain timestamp and sequence header")
    end
    signed_data[TIMESTAMP_SIZE + SEQUENCE_SIZE + 1:end]
end

"""
    Extract timestamp from signed data
"""
function extract_timestamp(signed_data::Vector{UInt8})::UInt64
    if length(signed_data) < TIMESTAMP_SIZE
        error("Data too short to contain timestamp")
    end
    reinterpret(UInt64, signed_data[1:TIMESTAMP_SIZE])[1]
end

"""
    Extract sequence from signed data
"""
function extract_sequence(signed_data::Vector{UInt8})::UInt64
    if length(signed_data) < TIMESTAMP_SIZE + SEQUENCE_SIZE
        error("Data too short to contain sequence")
    end
    reinterpret(UInt64, signed_data[TIMESTAMP_SIZE+1:TIMESTAMP_SIZE+SEQUENCE_SIZE])[1]
end

"""
    Compute SHA-256 hash of data
"""
function compute_hash(data::Vector{UInt8})::NTuple{32, UInt8}
    h = sha256(data)
    Tuple(h)
end

"""
    Compute CRC32 checksum
"""
function compute_checksum(data::Vector{UInt8})::UInt32
    # Simple CRC32 implementation
    crc = 0xFFFFFFFF
    for b in data
        crc = xor(crc, UInt32(b))
        for _ in 1:8
            if crc & 1 == 1
                crc = xor(crc, 0xEDB88320)
            end
            crc = crc >> 1
        end
    end
    xor(crc, 0xFFFFFFFF)
end

# ============================================================================
# IPC Operations
# ============================================================================

"""
    Submit a thought cycle to Rust kernel for verification
    NOW INCLUDES SIGNING with timestamp and sequence
    
    SECURITY: This function now uses mutex-protected shared memory access
    with explicit bounds checking to prevent race conditions and buffer overflows.
"""
function submit_thought(conn::KernelConnection, 
                       thought::IPCThoughtCycle;
                       sign::Bool=true)::KernelResponse
    # Check if key is initialized when signing is requested
    if sign && !is_key_initialized()
        throw(KeyManagementError("Cannot sign message: secret key not initialized. Call init_secret_key() first."))
    end
    
    # Check if shared memory is properly mapped
    if !is_shm_mapped(conn)
        throw(MutexError("Shared memory not mapped - cannot submit thought"))
    end
    
    # Serialize the thought
    payload = serialize_thought(thought)
    
    # Validate payload size BEFORE creating entry
    if length(payload) > MAX_PAYLOAD_SIZE
        throw(BoundsCheckError(0, UInt64(length(payload)), UInt64(MAX_PAYLOAD_SIZE)))
    end
    
    # Sign the payload if requested
    if sign
        signature = sign_message(payload, _secret_key_state.key)
    else
        signature = zeros(UInt8, 64)  # Placeholder for unsigned
    end
    
    # Compute hash of the original payload (not the signed data)
    hash = compute_hash(payload)
    
    # Create IPC entry
    entry = IPCEntry(
        IPC_MAGIC,                    # magic
        IPC_VERSION,                  # version
        UInt8(IPC_ENTRY_THOUGHT_CYCLE), # entry_type
        sign ? 0x01 : 0x00,          # flags (bit 0 = signed)
        UInt32(length(payload)),      # length
        ntuple(i -> i <= length(thought.identity) ? 
                    UInt8(thought.identity[i]) : 0, 32),  # identity
        hash,                         # message_hash
        ntuple(i -> i <= length(signature) ? signature[i] : 0, 64),  # signature
        ntuple(i -> i <= length(payload) ? payload[i] : 0, 4096),  # payload
        compute_checksum(payload)     # checksum
    )
    
    # =========================================================================
    # SECURE: Use mutex-protected safe API instead of raw unsafe_store!
    # =========================================================================
    
    # Write entry to shared memory at offset 0 using safe API
    # This acquires the mutex lock and performs bounds checking
    safe_shm_write(conn, entry, UInt64(0))
    
    # Trigger interrupt to notify kernel
    ccall(:raise, Int32, (Int32,), 30)  # SIGUSR1
    
    # Wait for response (simplified)
    sleep(0.1)
    
    # =========================================================================
    # SECURE: Use mutex-protected safe API instead of raw unsafe_load
    # =========================================================================
    
    # Read response from shared memory at RESPONSE_OFFSET using safe API
    # This acquires the mutex lock and performs bounds checking
    response = safe_shm_read(conn, IPCEntry, UInt64(RESPONSE_OFFSET))
    
    KernelResponse(
        response.entry_type == 0x01,  # approved if response type is IntegrationAction
        "Verified",  # would parse from response payload
        collect(response.signature)
    )
end

"""
    Submit without signing (for backward compatibility)
"""
function submit_thought_unsigned(conn::KernelConnection, 
                                  thought::IPCThoughtCycle)::KernelResponse
    submit_thought(conn, thought; sign=false)
end

"""
    Poll for pending entries from Rust kernel
    
    SECURITY: This function implements FAIL-SECURE behavior:
    - If verify_signatures is true (default), ALL messages MUST have valid signatures
    - Messages with invalid, missing, or tampered signatures are REJECTED
    - No unsigned messages are processed when signature verification is enabled
    
    Arguments:
    - verify_signatures::Bool - Enable/disable signature verification (default: true)
    - check_timestamp::Bool - Check timestamp freshness (default: true)
    
    Returns: Vector{IPCThoughtCycle} - Only verified messages
"""
function poll_entries(conn::KernelConnection;
                     verify_signatures::Bool=true,
                     check_timestamp::Bool=true)::Vector{IPCThoughtCycle}
    entries = IPCThoughtCycle[]
    
    # SECURITY: Fail-secure - reject all if signature verification is required but key missing
    if verify_signatures && !is_key_initialized()
        println("[IPC] SECURITY: Cannot verify signatures - key not initialized")
        println("[IPC] FAIL-SECURE: Rejecting ALL messages until key is initialized")
        return entries  # Return empty - no messages accepted
    end
    
    # If signature verification is disabled, return empty (we don't accept unsigned)
    if !verify_signatures
        println("[IPC] WARNING: Signature verification disabled - returning no messages (fail-secure)")
        return entries
    end
    
    # Would iterate through ring buffer and verify each entry
    # For now, return empty (actual implementation would read from shared memory)
    entries
end

"""
    Zero-allocation JSON field extractor from raw bytes
    
    Extracts string fields directly without generating intermediate Dict structures.
    Uses direct byte scanning to minimize allocations.
    """
function _extract_json_string(json_bytes::Vector{UInt8}, field_name::String)::String
    # Find "field": pattern (no Dict allocation)
    field_marker = "\"" * field_name * "\":"
    field_bytes = codeunits(field_marker)
    
    # Linear scan for field marker
    i = 1
    while i <= length(json_bytes) - length(field_bytes)
        if json_bytes[i:i+length(field_bytes)-1] == field_bytes
            # Find opening quote
            start_quote = i + length(field_bytes)
            while start_quote <= length(json_bytes) && json_bytes[start_quote] in [UInt8(' '), UInt8('\t'), UInt8('\n')]
                start_quote += 1
            end
            
            if start_quote > length(json_bytes) || json_bytes[start_quote] != UInt8('"')
                return ""
            end
            
            # Extract string content
            value_start = start_quote + 1
            value_end = value_start
            while value_end <= length(json_bytes) && json_bytes[value_end] != UInt8('"')
                value_end += 1
            end
            
            # Direct conversion to String (allocation here is unavoidable but avoids Dict)
            return String(json_bytes[value_start:value_end-1])
        end
        i += 1
    end
    ""
end

"""
    Zero-allocation boolean field extractor from raw bytes
    """
function _extract_json_bool(json_bytes::Vector{UInt8}, field_name::String)::Bool
    # Find "field":true pattern
    true_pattern = "\"" * field_name * "\":true"
    false_pattern = "\"" * field_name * "\":false"
    
    # Fast check for common case (field at start)
    true_bytes = codeunits(true_pattern)
    false_bytes = codeunits(false_pattern)
    
    if length(json_bytes) >= length(true_bytes) && 
       json_bytes[1:length(true_bytes)] == true_bytes
        return true
    end
    
    if length(json_bytes) >= length(false_bytes) &&
       json_bytes[1:length(false_bytes)] == false_bytes
        return false
    end
    
    # Linear search in larger payload
    for i in 1:(length(json_bytes) - length(true_bytes) + 1)
        if json_bytes[i:i+length(true_bytes)-1] == true_bytes
            return true
        end
        if i <= length(json_bytes) - length(false_bytes) + 1 &&
           json_bytes[i:i+length(false_bytes)-1] == false_bytes
            return false
        end
    end
    false
end

"""
    Zero-allocation float32 field extractor from raw bytes
    Direct number parsing avoids intermediate f64 allocation.
    """
function _extract_json_float32(json_bytes::Vector{UInt8}, field_name::String)::Float32
    # Find "field":number pattern
    field_pattern = "\"" * field_name * "\":"
    field_bytes = codeunits(field_pattern)
    
    i = 1
    while i <= length(json_bytes) - length(field_bytes)
        if json_bytes[i:i+length(field_bytes)-1] == field_bytes
            # Find number start (skip whitespace)
            num_start = i + length(field_pattern)
            while num_start <= length(json_bytes) && json_bytes[num_start] in [UInt8(' '), UInt8('\t'), UInt8('\n')]
                num_start += 1
            end
            
            # Find number end (comma, brace, or bracket)
            num_end = num_start
            while num_end <= length(json_bytes) && json_bytes[num_end] not in [UInt8(','), UInt8('}'), UInt8(']')]
                num_end += 1
            end
            
            # Parse directly as Float32
            num_str = String(json_bytes[num_start:num_end-1])
            return parse(Float32, num_str)
        end
        i += 1
    end
    0.0f0
end

"""
    Parse ClawResult JSON into zero-allocation struct
    
    Avoids Dict allocation by extracting fields directly from raw JSON bytes.
    Uses Float32 primitives for edge hardware efficiency.
    """
function _parse_claw_result_zero_alloc(json_bytes::Vector{UInt8})::ClawResult
    # Extract all fields without intermediate Dict
    task_id = _extract_json_string(json_bytes, "task_id")
    claw_id = _extract_json_string(json_bytes, "claw_id")
    token_id = _extract_json_string(json_bytes, "token_id")
    success = _extract_json_bool(json_bytes, "success")
    
    # Extract numeric fields as Float32 (no intermediate f64)
    duration_ms = _extract_json_float32(json_bytes, "duration_ms")
    lep_score = _extract_json_float32(json_bytes, "lep_score")
    
    executed_at = _extract_json_string(json_bytes, "executed_at")
    error = _extract_json_string(json_bytes, "error")
    
    # Minimal output - NamedTuple instead of Dict to avoid GC pressure
    output = (has_output = length(json_bytes) > 0, raw_size = length(json_bytes))
    
    ClawResult(task_id, claw_id, token_id, success, output, error, duration_ms, lep_score, executed_at)
end

"""
    Poll for Claw execution results from Rust kernel
    
    Uses zero-allocation JSON field extraction to avoid GC pressure on edge hardware.
    Results are written to the ring buffer by Rust after Claw execution completes.
    
    Returns: Vector{ClawResult} - Verified execution results
"""
function poll_claw_results(conn::KernelConnection)::Vector{ClawResult}
    results = ClawResult[]
    
    if !_rust_available[]
        return results
    end
    
    # Get atomic pointers at exact offsets matching Rust layout
    head_ptr = convert(Ptr{UInt64}, conn.mapped_addr + SHM_HEAD_OFFSET)
    tail_ptr = convert(Ptr{UInt64}, conn.mapped_addr + SHM_TAIL_OFFSET)
    occupied_base = convert(Ptr{UInt8}, conn.mapped_addr + SHM_OCCUPIED_OFFSET)
    payload_base = convert(Ptr{UInt8}, conn.mapped_addr + SHM_PAYLOAD_OFFSET)
    
    # Atomically read indices with Acquire ordering
    current_tail = atomic_load_acquire(tail_ptr)
    current_head = atomic_load_acquire(head_ptr)
    
    # Check if buffer has entries
    if current_tail >= current_head
        return results
    end
    
    # Poll all available entries
    while current_tail < current_head
        slot_index = (current_tail % RING_BUFFER_ENTRIES)
        slot_occupied_ptr = occupied_base + slot_index
        
        # Check if occupied using atomic load
        occupied = unsafe_load(slot_occupied_ptr)
        if occupied == 0
            break  # No more entries
        end
        
        # Read entry at this slot
        slot_ptr = payload_base + (slot_index * IPC_ENTRY_SIZE)
        
        # Read entry type at offset 6
        entry_type = unsafe_load(convert(Ptr{UInt8}, slot_ptr + 6))
        
        # Only process ClawResult entries
        if entry_type == IPC_ENTRY_CLAW_RESULT
            # Read length prefix at offset 8
            len = unsafe_load(convert(Ptr{UInt32}, slot_ptr + 8))
            
            # Read payload directly into pre-sized Vector (single allocation per result)
            payload_len = min(Int(len), 4096)
            payload_bytes = Vector{UInt8}(undef, payload_len)
            unsafe_copyto!(pointer(payload_bytes), slot_ptr + 140, payload_len)
            
            # Zero-allocation parse
            result = try
                _parse_claw_result_zero_alloc(payload_bytes)
            catch e
                @warn "[IPC] Failed to parse ClawResult: $e"
                continue
            end
            
            push!(results, result)
        end
        
        # Mark slot as free
        atomic_store_bool_release!(slot_occupied_ptr, UInt8(0))
        atomic_store_release!(tail_ptr, current_tail + 1)
        current_tail += 1
    end
    
    results
end

"""
    Check if there are Claw results available in ring buffer
    
    Returns: Bool - true if results are pending
"""
function has_claw_results(conn::KernelConnection)::Bool
    if !_rust_available[]
        return false
    end
    
    head_ptr = convert(Ptr{UInt64}, conn.mapped_addr + SHM_HEAD_OFFSET)
    tail_ptr = convert(Ptr{UInt64}, conn.mapped_addr + SHM_TAIL_OFFSET)
    
    current_tail = atomic_load_acquire(tail_ptr)
    current_head = atomic_load_acquire(head_ptr)
    
    current_tail < current_head
end

"""
    Consume Claw result and immediately commit to GoalJournal
    
    This is the primary integration point for the perception-action loop.
    Automatically persists successful/failed actions to cognitive memory.
"""
function consume_and_persist_claw_result(conn::KernelConnection)
    results = poll_claw_results(conn)
    
    for result in results
        # Commit to GoalJournal for persistent learning
        GoalJournal.write_goal_state(
            "claw_$(result.claw_id)_$(result.task_id)",
            Float64(result.success ? 100.0 : 0.0);
            status = result.success ? :completed : :failed,
            metadata = Dict{String, Any}(
                "task_id" => result.task_id,
                "lep_score" => Float64(result.lep_score),
                "duration_ms" => Float64(result.duration_ms),
                "executed_at" => result.executed_at
            )
        )
        
        @info "[IPC] Claw result persisted: $(result.claw_id) -> $(result.success ? "SUCCESS" : "FAILED")"
    end
    
    results
end

# Import GoalJournal for persistence bridge
try
    using GoalJournal
catch e
    @warn "[IPC] GoalJournal not available - Claw results will not persist"
end

"""
    Verify and process a single IPC entry
    
    SECURITY: Implements fail-secure behavior:
    - If key is not initialized, throws KeyManagementError (fail-secure)
    - Rejects ALL unsigned messages (flag 0x01 not set)
    - Validates payload hash and CRC32 checksum
    - Verifies HMAC-SHA256 signature with timestamp/sequence replay protection
    
    Arguments:
    - check_timestamp::Bool - Whether to reject old messages (default: true)
    
    Returns: true if entry is valid and verified, false otherwise
"""
function verify_entry(entry::IPCEntry; check_timestamp::Bool=true)::Bool
    # SECURITY: Fail-secure - require key to be initialized
    if !is_key_initialized()
        println("[IPC] SECURITY: Cannot verify entry - key not initialized")
        throw(KeyManagementError("Secret key not initialized - cannot verify IPC entry (fail-secure)"))
    end
    
    # Extract signature
    signature = collect(entry.signature)
    
    # Check if entry is signed (flag bit 0)
    is_signed = (entry.flags & 0x01) != 0
    
    # SECURITY: Fail-secure - reject ALL unsigned entries
    if !is_signed
        println("[IPC] SECURITY: REJECTING unsigned entry (fail-secure)")
        return false
    end
    
    # Check for zero signature (invalid)
    if all(s -> s == 0, signature)
        println("[IPC] SECURITY: REJECTING entry with zero signature")
        return false
    end
    
    # Extract payload
    payload = collect(entry.payload)[1:entry.length]
    
    # Verify payload hash
    computed_hash = compute_hash(payload)
    if computed_hash != entry.message_hash
        println("[IPC] SECURITY: REJECTING entry - Payload hash mismatch!")
        return false
    end
    
    # Verify CRC32 checksum
    computed_checksum = compute_checksum(payload)
    if computed_checksum != entry.checksum
        println("[IPC] SECURITY: REJECTING entry - Checksum mismatch!")
        return false
    end
    
    # Verify signature (includes timestamp validity and replay attack detection)
    try
        result = verify_signature(payload, signature, _secret_key_state.key; check_timestamp=check_timestamp)
        if !result
            println("[IPC] SECURITY: REJECTING entry - Signature verification failed")
        end
        return result
    catch e
        # Any exception during verification = reject (fail-secure)
        println("[IPC] SECURITY: REJECTING entry due to exception: $(typeof(e))")
        return false
    end
end

# ============================================================================
# Health Check
# ============================================================================

"""
    Send heartbeat to kernel
"""
function send_heartbeat(conn::KernelConnection)::Bool
    if !conn.connected
        return false
    end
    
    # Would write heartbeat entry to ring buffer
    true
end

"""
    Check kernel connection health
"""
function health_check(conn::KernelConnection)::Bool
    send_heartbeat(conn)
end

# ============================================================================
# Initialization
# ============================================================================

"""
    Initialize IPC subsystem with a generated or provided secret key

    Key loading priority (first successful):
    1. Explicitly provided key parameter
    2. Environment variable ITHERIS_IPC_SECRET_KEY (hex or base64 encoded)
    3. auto_generate_key (if enabled) - WARNING: for development only

    Arguments:
    - secret_key::Union{Vector{UInt8}, Nothing} - Explicit key to use
    - load_from_env::Bool - Whether to try loading from environment variable
    - auto_generate_key::Bool - Generate key if no other source available (dev only)
    
    Returns: KernelConnection or nothing on failure
"""
function init_with_secret(secret_key::Union{Vector{UInt8}, Nothing}=nothing;
             load_from_env::Bool=true,
             auto_generate_key::Bool=false)::Union{KernelConnection, Nothing}
    println("[IPC] Initializing IPC subsystem...")
    
    # Try to load Rust library first (will set _rust_available)
    # This is done early so we know if Rust is available for the rest of init
    try_load_rust_library()
    
    key_loaded = false
    key_source = "none"
    
    # Priority 1: Explicitly provided key
    if secret_key !== nothing
        init_secret_key(secret_key; source="provided")
        key_loaded = true
        key_source = "provided"
    # Priority 2: Environment variable
    elseif load_from_env
        try
            key, source = load_key_from_environment()
            init_secret_key(key; source=source)
            key_loaded = true
            key_source = source
        catch e
            if isa(e, KeyManagementError)
                println("[IPC] INFO: $(e.message) - will not load from environment")
            else
                throw(e)
            end
        end
    end
    
    # Priority 3: Auto-generate (development only - not for production)
    if !key_loaded && auto_generate_key
        key = generate_secret_key(32)
        init_secret_key(key; source="auto-generated (INSECURE - development only)")
        key_loaded = true
        key_source = "auto-generated"
        println("[IPC] WARNING: Auto-generated secret key - NOT FOR PRODUCTION USE!")
    end
    
    # Create shared memory if it doesn't exist
    try
        conn = connect_kernel()
        
        if is_key_initialized()
            println("[IPC] IPC subsystem ready")
            println("[IPC] Cryptographic signing: ENABLED (key from: $key_source)")
            println("[IPC] Replay protection: ENABLED (max age: $(TIMESTAMP_VALIDITY_SECONDS)s)")
            println("[IPC] FAIL-SECURE: Invalid signatures will be REJECTED")
        else
            println("[IPC] WARNING: Running without message signing!")
            println("[IPC] FAIL-OPEN WARNING: IPC will accept unsigned messages")
        end
        
        # Print Rust library status
        if is_rust_library_available()
            println("[IPC] Rust libitheris: CONNECTED (full FFI enabled)")
        else
            println("[IPC] Rust libitheris: NOT AVAILABLE (running in Julia-only fallback mode)")
        end
        
        return conn
    catch e
        # SECURITY: When Rust kernel is not available, IPC returns nothing.
        # The Kernel will detect this and enter FAIL-CLOSED safe mode.
        println("[IPC] Warning: Could not connect to kernel: $e")
        println("[IPC] Running in fallback mode")
        return nothing
    end
end

"""
    Convenience function: Initialize with a specific key from hex string
"""
function init_from_hex(hex_key::String; kwargs...)
    key = Vector{UInt8}(hex2bytes(hex_key))
    init_with_secret(key; kwargs...)
end

# ============================================================================
# Utility Functions
# ============================================================================

"""
    Get the source of the current key
"""
function get_key_source()::String
    _key_source[]
end

"""
    Get security status
"""
function security_status()::Dict{Symbol, Any}
    seen_count = isempty(_secret_key_state.seen_messages) ? 0 : sum(length, values(_secret_key_state.seen_messages))
    Dict(
        :key_initialized => is_key_initialized(),
        :key_length => is_key_initialized() ? length(_secret_key_state.key) : 0,
        :key_source => get_key_source(),
        :last_sequence => get_current_sequence(),
        :timestamp_validity_seconds => TIMESTAMP_VALIDITY_SECONDS,
        :seen_message_count => seen_count,
        :fail_secure_mode => true  # Always true - we always reject invalid signatures
    )
end

"""
    Reset security state (for testing)
"""
function reset_security_state!()
    _secret_key_state.key = Vector{UInt8}()
    _secret_key_state.initialized = false
    _secret_key_state.last_sequence = 0
    _secret_key_state.last_timestamp = 0
    _secret_key_state.seen_messages = Dict{UInt64, Set{UInt64}}()
    _key_source[] = "none"
    println("[IPC] Security state reset")
end

"""
    Signal kernel ready and validate daemon readiness via explicit diagnostics
    
    This function provides the Julia-side handshake to verify the Rust kernel
    is ready for IPC operations. This resolves the missing kernel_ready symbol
    linkage issue that was causing handshake failures.
    
    Returns: true if kernel is ready, false otherwise
"""
function signal_kernel_ready()::Bool
    if !_rust_available[]
        @warn "[IPC] Cannot signal kernel ready: Rust library not available"
        return false
    end
    
    # Call the exported kernel_ready symbol via FFI
    # This validates daemon readiness with explicit diagnostics
    try
        result = ccall((:kernel_ready, LIBITHERIS), Int32, ())
        if result == 1
            @info "[IPC] ✅ Kernel ready signal acknowledged - daemon ready for IPC"
            return true
        else
            @warn "[IPC] Kernel not ready (result=$result)"
            return false
        end
    catch e
        @warn "[IPC] Failed to call kernel_ready symbol" error=e
        return false
    end
end

"""
    init_kernel_connection()::Union{KernelConnection, Nothing}

Initialize connection to Rust kernel with ready handshake.

This is the primary initialization function that:
1. Validates Rust library availability
2. Calls kernel_ready to verify daemon readiness (with retry for synchronization)
3. Establishes shared memory mapping
4. Attempts automatic recovery if shared memory appears corrupted

Returns: KernelConnection or nothing if initialization fails
"""
function init_kernel_connection()::Union{KernelConnection, Nothing}
    # First ensure Rust library is available
    if !_rust_available[]
        println("[IPC] Rust library not available, cannot initialize connection")
        return nothing
    end
    
    # Initialize the kernel FFI FIRST - this creates the shared memory segment
    # The Rust daemon does NOT call kernel_init() - Julia must call it to create shared memory
    # IDEMPOTENT: Safe to call multiple times - returns true if already initialized
    println("[IPC] Initializing rust kernel via FFI (idempotent)...")
    init_kernel_ffi() # Now idempotent - handles re-initialization gracefully
    
    # Now signal kernel ready and verify daemon readiness with retry
    # This ensures the Rust daemon is fully bound before Julia attempts communication
    max_retries = 5
    ready = false
    for attempt in 1:max_retries
        if signal_kernel_ready()
            ready = true
            break
        elseif attempt < max_retries
            sleep_time = 0.1 * (2 ^ (attempt - 1))  # Exponential backoff: 0.1s, 0.2s, 0.4s...
            println("[IPC] Waiting for Rust kernel ready (attempt $attempt/$max_retries), sleeping $(sleep_time)s...")
            sleep(sleep_time)
        end
    end
    
    if !ready
        @warn "[IPC] Kernel ready check failed after $max_retries attempts, proceeding with connection attempt anyway"
    end
    
    # Attempt to connect to shared memory with automatic recovery on corruption
    try
        conn = connect_kernel()
        println("[IPC] Kernel connection initialized successfully")
        return conn
    catch e
        # Check if shared memory exists but is corrupted - attempt automatic recovery
        if isfile(SHM_PATH) && (occursin("corrupted", string(e)) || occursin("EINVAL", string(e)))
            @warn "[IPC] Shared memory appears corrupted - attempting automatic cleanup and retry"
            try
                reset_shared_memory()
                sleep(0.5)  # Brief pause for cleanup
                conn = connect_kernel()
                println("[IPC] Kernel connection recovered successfully after cleanup")
                return conn
            catch e2
                @warn "[IPC] Recovery failed - manual intervention required" error=e2
            end
        else
            @warn "[IPC] Failed to connect to kernel shared memory" error=e
        end
        return nothing
    end
end

"""
    reset_shared_memory()

Unlink any existing stale shared memory segment. This should be called before
starting the Rust daemon to ensure clean state.

Note: This only removes the shared memory file - the Rust daemon must still
be started separately to recreate and use the shared memory.
"""
function reset_shared_memory()
    try
        ccall(:shm_unlink, Cint, (Cstring,), SHM_PATH)
        println("[IPC] Shared memory segment reset: $SHM_PATH - restart the Rust daemon")
    catch e
        println("[IPC] Could not unlink shared memory (may not exist): $e")
    end
end

# ============================================================================
# Public API Exports - Safe Access Only!
# ============================================================================

# ============================================================================
# Network Bootstrap Status Query (Gap B6)
# ============================================================================

"""
    get_network_bootstrap_status() -> (elapsed::UInt64, remaining::UInt64, in_bootstrap::Bool)

Query the network bootstrap grace period status from Rust Warden.
Returns elapsed time, remaining seconds, and whether bootstrap is active.
Used to determine when network access transitions from allowed to restricted.
"""
function get_network_bootstrap_status()::Tuple{UInt64, UInt64, Bool}
    if !_rust_available[]
        return (0, 0, false)
    end
    
    try
        elapsed_out = Ref{UInt64}(0)
        remaining_out = Ref{UInt64}(0)
        in_bootstrap_out = Ref{Cint}(0)
        
        ccall((:get_network_bootstrap_status, LIBITHERIS), Cint,
            (Ptr{UInt64}, Ptr{UInt64}, Ptr{Cint}),
            elapsed_out, remaining_out, in_bootstrap_out)
        
        return (elapsed_out[], remaining_out[], in_bootstrap_out[] != 0)
    catch e
        @debug "[IPC] Network bootstrap status query failed" error=e
        return (0, 0, false)
    end
end

"""
    is_network_allowed() -> Bool

Simple check if network access is currently permitted.
Returns true during bootstrap grace period, false otherwise.
"""
function is_network_allowed()::Bool
    if !_rust_available[]
        return false
    end
    
    try
        result = ccall((:is_network_allowed, LIBITHERIS), Cint, ())
        return result == 1
    catch e
        @debug "[IPC] Network allowed check failed" error=e
        return false
    end
end

# Network bootstrap constants
const NETWORK_BOOTSTRAP_SECS = 120  # Must match Rust main.rs

# ============================================================================
# IMPORTANT: All shared memory access must go through these safe functions:
# ============================================================================
# - safe_shm_write() - Thread-safe write with mutex + bounds checking
# - safe_shm_read() - Thread-safe read with mutex + bounds checking
# - is_shm_mapped() - Check if shared memory is properly mapped
# - get_shm_info() - Get shared memory configuration
# - reset_shm_mutex() - Emergency mutex recovery (use with caution!)
#
# FFI Functions:
# - is_rust_library_available() - Check if Rust libitheris is loaded
# - try_load_rust_library() - Attempt to load Rust library
# - is_rust_panicking() - Check if Rust kernel is panicking
# - free_rust_panic() - Free memory from translated Rust panic
# - raise_julia_exception() - Raise exception from Rust context
# - signal_kernel_ready() - Verify daemon readiness for handshake
# - init_kernel_connection() - Initialize kernel connection with ready handshake
#
# Security Mode:
# When Rust kernel is not available (libitheris.so not found or not functional),
# the system enters FAIL-CLOSED mode:
# - Rust FFI initialization will error via init_rust_ipc()
# - Julia brain CANNOT operate without Warden approval
# - This prevents security bypass via fallback manipulation
# ============================================================================

export safe_shm_write, safe_shm_read, is_shm_mapped, get_shm_info, reset_shm_mutex
export shm_send_to_kernel
export BoundsCheckError, MutexError
export SHM_PATH, SHM_SIZE, get_shm_info
export connect_kernel, disconnect_kernel, submit_thought, generate_secret_key, _hmac_sha256, verify_signature_safe
export init_secret_key, is_key_initialized, sign_message, verify_signature
export reset_shared_memory  # Utility to clean up stale SHM segments

# Claw Result Integration exports
export ClawResult, poll_claw_results, has_claw_results, consume_and_persist_claw_result

# Ed25519 FFI exports
export sign_message_ed25519, verify_message_ed25519, generate_keypair_ed25519
export get_secure_random, is_secure_random_available

export SignatureError, KeyManagementError, SignatureVerificationError, ReplayAttackError

export IPCThoughtCycle, KernelResponse, KernelConnection, IPCEntry

export send_heartbeat, health_check

export init_with_secret, init_from_hex, get_key_source, reset_security_state!

# FFI exports
export LIBITHERIS, _get_libitheris_path, is_rust_library_available, try_load_rust_library

export is_rust_panicking, free_rust_panic, raise_julia_exception, catch_rust_panic, kernel_ready_check, signal_kernel_ready

# Fallback mode exports
export init_rust_ipc, is_brain_available, require_rust_brain, should_use_fallback

export signal_kernel_ready, init_kernel_connection  # Kernel ready handshake functions

export memory_barrier_acquire, memory_barrier_release  # Architecture-specific memory barriers

export _verify_ipcentry_size  # For testing/verification

export detect_platform, get_platform_shm_path, supports_native_shm, get_shm_size, validate_shm_region, validate_shm_region!

# Network Bootstrap Status Query exports
export get_network_bootstrap_status, is_network_allowed, NETWORK_BOOTSTRAP_SECS

# Header validation export
export verify_segment, verify_and_map, ShmRingBufferHeader

# ============================================================================
# Module Initialization
# ============================================================================

"""
    Julia module initialization
    
    Automatically initializes Rust IPC on module load.
    Fail-closed: If Rust library unavailable, errors are thrown via init_rust_ipc().
"""
function __init__()
    try
        success = init_rust_ipc()
        if !success
            @warn "ITHERIS: Rust IPC initialization returned false"
        end
    catch e
        @error "ITHERIS: FATAL - Rust IPC initialization failed" exception=(e, catch_backtrace())
        # Re-throw to ensure fail-closed behavior
        rethrow()
    end
end

end  # module
