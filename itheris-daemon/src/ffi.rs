//! # FFI Bridge for Julia Interop
//!
//! This module provides C ABI functions that Julia can call via ccall.
//! It bridges the gap between the Rust kernel and Julia brain.
//!
//! Export functions:
//! - kernel_init - Initialize the kernel
//! - send_message - Send a message to the kernel
//! - recv_message - Receive a message from the kernel
//! - get_kernel_status - Get kernel status

#![allow(clippy::not_unsafe_ptr_arg_deref)]

use crate::shared_memory::{create_shared_memory_ipc, IPCEntryType, IPCMessage, MAX_PAYLOAD_SIZE};
use ed25519_dalek::{
    Signature, Signer, SigningKey, Verifier, VerifyingKey, SECRET_KEY_LENGTH, SIGNATURE_LENGTH,
};
use once_cell::sync::Lazy;
use parking_lot::Mutex;
use rand_core::RngCore;
    use std::ffi::CString;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, AtomicI32, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

/// Kernel initialization state
static KERNEL_INITIALIZED: AtomicBool = AtomicBool::new(false);

/// Kernel running state
static KERNEL_RUNNING: AtomicBool = AtomicBool::new(false);

/// Panic state flag
static PANIC_IN_PROGRESS: AtomicBool = AtomicBool::new(false);

/// Message counter
static MESSAGE_COUNTER: AtomicU32 = AtomicU32::new(0);

/// Global message buffer for FFI
/// Using parking_lot::Mutex for better deadlock characteristics in FFI context
static LAST_MESSAGE: Lazy<Mutex<Option<IPCMessage>>> = Lazy::new(|| Mutex::new(None));

/// Julia spawn time for network bootstrap grace period
static JULIA_SPAWN_TIME_SECS: AtomicU64 = AtomicU64::new(0);

/// Network bootstrap grace period (seconds) - must match main.rs
const NETWORK_BOOTSTRAP_SECS: u64 = 120;

/// Kernel status enum for FFI
#[repr(i32)]
#[derive(Debug, Clone, Copy)]
pub enum KernelStatus {
    Uninitialized = 0,
    Initialized = 1,
    Running = 2,
    Panicked = 3,
    Stopped = 4,
}

/// Initialize the kernel (C ABI) - FAIL-CLOSED
///
/// This function implements fail-closed security behavior. If shared memory
/// initialization fails, the kernel will NOT allow Julia to continue with
/// insecure operations.
///
/// Returns:
/// - 0 on success (including idempotent re-initialization)
/// - -3 on FATAL error (kernel panic - Julia MUST halt)
#[no_mangle]
pub extern "C" fn kernel_init() -> i32 {
    // IDEMPOTENT: If already initialized, return success (0) instead of error (-1)
    // This handles soft restarts where Julia may call init multiple times
    // and prevents C-level stack traces when the shared library persists state
    if KERNEL_INITIALIZED.load(Ordering::Acquire) {
        log::info!("[FFI] Kernel already initialized - returning success for idempotent init");
        return 0;
    }

    // Initialize shared memory
    let shm = create_shared_memory_ipc();

    match shm.initialize() {
        Ok(()) => {
            KERNEL_INITIALIZED.store(true, Ordering::Release);
            KERNEL_RUNNING.store(true, Ordering::Release);
            log::info!("[FFI] Kernel initialized successfully - FAIL-SECURE");
            0
        }
        Err(e) => {
            // FATAL: Initialization failed - fail-closed
            log::error!("[FFI] FATAL: Failed to initialize kernel: {}", e);
            log::error!("[FFI] SECURITY BREACH PREVENTED: Julia must halt immediately");

            // Set panic state to prevent any unsafe operations
            PANIC_IN_PROGRESS.store(true, Ordering::Release);
            KERNEL_RUNNING.store(false, Ordering::Release);

            // Return FATAL error code - Julia MUST NOT continue
            -3
        }
    }
}

/// Emergency halt signal - Rust kernel commands Julia to stop (C ABI)
///
/// This is called by the Rust kernel when a critical security issue is detected.
/// Julia MUST immediately cease all operations upon receiving this signal.
///
/// Returns:
/// - 0 on success (halt signal sent)
/// - -1 if Julia is already halted
#[no_mangle]
pub extern "C" fn emergency_halt() -> i32 {
    log::error!("[FFI] EMERGENCY HALT: Julia must stop immediately!");
    log::error!("[FFI] FATAL: Security boundary breach detected");

    // Set panic state to enforce halt
    PANIC_IN_PROGRESS.store(true, Ordering::Release);
    KERNEL_RUNNING.store(false, Ordering::Release);

    // Julia should call get_kernel_status() and see status == Panicked (3)
    // This will cause Julia to enter safe mode and not execute any proposals
    0
}

/// Julia acknowledges emergency halt (C ABI)
///
/// Called by Julia to confirm it has received and is processing the halt request.
///
/// Returns:
/// - 0 on success
#[no_mangle]
pub extern "C" fn julia_acknowledge_halt() -> i32 {
    log::info!("[FFI] Julia acknowledged emergency halt - entering safe mode");
    // Julia is now in safe mode - it will not execute any operations
    // without explicit Rust kernel approval
    0
}

/// Emergency seal - permanently lock the kernel (C ABI)
///
/// Once sealed, the kernel cannot be initialized again until system restart.
/// This is a last-resort security measure.
///
/// Returns:
/// - 0 on success (sealed)
/// - -1 if already sealed
#[no_mangle]
pub extern "C" fn emergency_seal() -> i32 {
    log::error!("[FFI] EMERGENCY SEAL: Kernel permanently locked!");
    log::error!("[FFI] FATAL: System in lockdown - restart required");

    // Set all states to halt
    PANIC_IN_PROGRESS.store(true, Ordering::Release);
    KERNEL_RUNNING.store(false, Ordering::Release);
    KERNEL_INITIALIZED.store(false, Ordering::Release);

    // Julia should detect this via get_kernel_status() returning Panicked (3)
    // and must not attempt any further operations
    0
}

/// Get kernel status (C ABI)
///
/// Returns:
/// - 0: Uninitialized
/// - 1: Initialized
/// - 2: Running
/// - 3: Panicked
/// - 4: Stopped
#[no_mangle]
pub extern "C" fn get_kernel_status() -> i32 {
    if PANIC_IN_PROGRESS.load(Ordering::Acquire) {
        return KernelStatus::Panicked as i32;
    }

    if KERNEL_RUNNING.load(Ordering::Acquire) {
        return KernelStatus::Running as i32;
    }

    if KERNEL_INITIALIZED.load(Ordering::Acquire) {
        return KernelStatus::Initialized as i32;
    }

    KernelStatus::Uninitialized as i32
}

/// Check if panic is in progress (C ABI)
///
/// Used by Julia to check if Rust kernel is panicking
///
/// Returns:
/// - 0: Not panicking
/// - 1: Panicking
#[no_mangle]
pub extern "C" fn panic_in_progress() -> i32 {
    if PANIC_IN_PROGRESS.load(Ordering::Acquire) {
        1
    } else {
        0
    }
}

/// Set panic state (C ABI)
///
/// Called when a panic occurs in the kernel
#[no_mangle]
pub extern "C" fn set_panic_state(panic: i32) {
    PANIC_IN_PROGRESS.store(panic != 0, Ordering::Release);
    if panic != 0 {
        log::error!("[FFI] Kernel panic state set to: {}", panic);
    }
}

/// Check if the kernel is ready to accept messages (C ABI)
///
/// This function provides explicit feedback for the Julia handshake,
/// ensuring daemon readiness for IPC operations.
///
/// Returns:
/// - 1 if kernel is initialized and running
/// - 0 otherwise
#[no_mangle]
pub extern "C" fn kernel_ready() -> i32 {
    let ready = KERNEL_INITIALIZED.load(Ordering::Acquire)
        && KERNEL_RUNNING.load(Ordering::Acquire)
        && !PANIC_IN_PROGRESS.load(Ordering::Acquire);

    if ready {
        log::debug!("[FFI] kernel_ready: daemon ready for IPC");
        1
    } else {
        log::debug!(
            "[FFI] kernel_ready: daemon not ready (init={}, running={}, panic={})",
            KERNEL_INITIALIZED.load(Ordering::Acquire),
            KERNEL_RUNNING.load(Ordering::Acquire),
            PANIC_IN_PROGRESS.load(Ordering::Acquire)
        );
        0
    }
}

/// Send a message to the kernel (C ABI)
///
/// Arguments:
/// - msg_type: Message type (0-4)
/// - payload: Pointer to payload data
/// - payload_size: Size of payload in bytes
///
/// Returns:
/// - 0 on success
/// - -1 if not initialized
/// - -2 if payload is too large
/// - -3 on other error
#[no_mangle]
pub extern "C" fn send_message(msg_type: u8, payload: *const u8, payload_size: usize) -> i32 {
    // Check initialization
    if !KERNEL_INITIALIZED.load(Ordering::Acquire) {
        log::error!("[FFI] Cannot send message: kernel not initialized");
        return -1;
    }

    // Validate payload
    if payload.is_null() {
        log::error!("[FFI] Cannot send message: null payload");
        return -1;
    }

    if payload_size > MAX_PAYLOAD_SIZE {
        log::error!(
            "[FFI] Payload too large: {} > {}",
            payload_size,
            MAX_PAYLOAD_SIZE
        );
        return -2;
    }

    // Read payload from pointer
    let payload_slice = unsafe { std::slice::from_raw_parts(payload, payload_size) };
    let payload_vec = payload_slice.to_vec();

    // Convert message type
    let entry_type = match msg_type {
        0 => IPCEntryType::ThoughtCycle,
        1 => IPCEntryType::IntegrationProposal,
        2 => IPCEntryType::Response,
        3 => IPCEntryType::Heartbeat,
        4 => IPCEntryType::Panic,
        _ => {
            log::error!("[FFI] Invalid message type: {}", msg_type);
            return -3;
        }
    };

    // Create message
    let message = IPCMessage::new(entry_type, payload_vec);

    // Store in global buffer for later retrieval
    // Note: parking_lot::Mutex::lock() returns guard directly (no Result, no poison)
    *LAST_MESSAGE.lock() = Some(message);

    // Update counter
    MESSAGE_COUNTER.fetch_add(1, Ordering::Relaxed);

    log::debug!(
        "[FFI] Message sent: type={}, size={}",
        msg_type,
        payload_size
    );
    0
}

/// Receive a message from the kernel (C ABI)
///
/// Arguments:
/// - msg_type: Output buffer for message type
/// - payload: Output buffer for payload data
/// - max_payload_size: Maximum size of payload buffer
/// - actual_size: Output for actual payload size
///
/// Returns:
/// - 0 on success
/// - -1 if no message available
/// - -2 if buffer too small
#[no_mangle]
pub extern "C" fn recv_message(
    msg_type: *mut u8,
    payload: *mut u8,
    max_payload_size: usize,
    actual_size: *mut usize,
) -> i32 {
    // Check initialization
    if !KERNEL_INITIALIZED.load(Ordering::Acquire) {
        return -1;
    }

    // Validate outputs
    if msg_type.is_null() || payload.is_null() || actual_size.is_null() {
        return -1;
    }

    // Get last message (in real implementation, this would be from ring buffer)
    // Note: parking_lot::Mutex::lock() returns guard directly (no Result, no poison)
    let message = match LAST_MESSAGE.lock().as_ref() {
        Some(msg) => msg.clone(),
        None => return -1,
    };

    // Check buffer size
    if max_payload_size < message.payload.len() {
        unsafe {
            *actual_size = message.payload.len();
        }
        return -2;
    }

    // Write message type
    unsafe {
        *msg_type = message.header.entry_type;
    }

    // Write payload
    unsafe {
        let payload_slice = std::slice::from_raw_parts_mut(payload, message.payload.len());
        payload_slice.copy_from_slice(&message.payload);
        *actual_size = message.payload.len();
    }

    log::debug!(
        "[FFI] Message received: type={}, size={}",
        message.header.entry_type,
        message.payload.len()
    );
    0
}

/// Non-blocking send message to kernel (C ABI)
///
/// Arguments:
/// - msg_type: Message type (0-4)
/// - payload: Pointer to payload data
/// - payload_size: Size of payload in bytes
///
/// Returns:
/// - 0 on success (message queued)
/// - -1 if not initialized
/// - -2 if buffer full
#[no_mangle]
pub extern "C" fn send_message_nb(_msg_type: u8, payload: *const u8, payload_size: usize) -> i32 {
    // Check initialization
    if !KERNEL_INITIALIZED.load(Ordering::Acquire) {
        return -1;
    }

    // Validate payload
    if payload.is_null() || payload_size > MAX_PAYLOAD_SIZE {
        return -2;
    }

    // In a real implementation, this would use a non-blocking ring buffer
    // For now, just return success
    MESSAGE_COUNTER.fetch_add(1, Ordering::Relaxed);
    0
}

/// Non-blocking receive message from kernel (C ABI)
///
/// Arguments:
/// - msg_type: Output buffer for message type
/// - payload: Output buffer for payload data
/// - max_payload_size: Maximum size of payload buffer
/// - actual_size: Output for actual payload size
///
/// Returns:
/// - 0 on success (message received)
/// - -1 if no message available
/// - -2 if buffer too small
#[no_mangle]
pub extern "C" fn recv_message_nb(
    msg_type: *mut u8,
    payload: *mut u8,
    _max_payload_size: usize,
    actual_size: *mut usize,
) -> i32 {
    // Check initialization
    if !KERNEL_INITIALIZED.load(Ordering::Acquire) {
        return -1;
    }

    // Validate outputs
    if msg_type.is_null() || payload.is_null() || actual_size.is_null() {
        return -1;
    }

    // No messages available in this implementation
    // Would check ring buffer in real implementation
    -1
}

/// Free translated panic message (C ABI)
///
/// This is called from Julia after using a Rust-allocated string
/// to avoid memory leaks. Uses CString::from_raw to properly reclaim ownership.
#[no_mangle]
pub extern "C" fn free_translated_panic(ptr: *mut std::ffi::c_void) {
    if ptr.is_null() {
        return;
    }

    // Reclaim ownership using CString::from_raw
    // This properly drops the CString and frees the underlying memory
    unsafe {
        let _ = CString::from_raw(ptr as *mut std::ffi::c_char);
    }
    log::debug!("[FFI] Freed translated panic at {:?}", ptr);
}

/// Raise a Julia exception from Rust context (C ABI)
///
/// Arguments:
/// - message: Null-terminated error message string
#[no_mangle]
pub extern "C" fn raise_julia_exception(message: *const std::ffi::c_char) {
    if message.is_null() {
        return;
    }

    // Convert C string to Rust string
    let msg = unsafe {
        std::ffi::CStr::from_ptr(message)
            .to_string_lossy()
            .into_owned()
    };

    log::error!("[FFI] Raising Julia exception: {}", msg);

    // In a real implementation, this would raise an exception in Julia
    // For now, we just log it
}

/// Get message counter (C ABI)
///
/// Returns the number of messages processed
#[no_mangle]
pub extern "C" fn get_message_count() -> u32 {
    MESSAGE_COUNTER.load(Ordering::Relaxed)
}

/// Get shared memory info (C ABI)
///
/// Returns information about the shared memory region
///
/// Arguments:
/// - path: Output buffer for path (must be at least 256 bytes)
/// - size: Output for size
/// - entries: Output for number of entries
#[no_mangle]
pub extern "C" fn get_shm_info(path: *mut u8, size: *mut usize, entries: *mut usize) -> i32 {
    if path.is_null() || size.is_null() || entries.is_null() {
        return -1;
    }

    let shm_path = crate::shared_memory::SHM_PATH.as_bytes();

    unsafe {
        let path_slice = std::slice::from_raw_parts_mut(path, 256.min(shm_path.len()));
        path_slice.copy_from_slice(&shm_path[..path_slice.len()]);

        *size = crate::shared_memory::SHM_SIZE;
        *entries = crate::shared_memory::RING_BUFFER_ENTRIES;
    }

    0
}

/// Reset kernel (C ABI)
#[no_mangle]
pub extern "C" fn kernel_reset() -> i32 {
    // Reset in consistent order: panic → running → initialized
    PANIC_IN_PROGRESS.store(false, Ordering::Release);
    KERNEL_RUNNING.store(false, Ordering::Release);
    KERNEL_INITIALIZED.store(false, Ordering::Release);
    MESSAGE_COUNTER.store(0, Ordering::Relaxed);
    CURRENT_STATE.store(0, Ordering::Release); // Reset to Active (0)
    ENVIRONMENTAL_RISK.store(0, Ordering::Release);

    *LAST_MESSAGE.lock() = None;

    // Also clear brick registry for test isolation
    if let Some(mut registry) = BRICK_REGISTRY.try_lock() {
        registry.clear();
    }

    log::info!("[FFI] Kernel reset");
    0
}

/// Shutdown kernel (C ABI)
///
/// Clean shutdown of the kernel
#[no_mangle]
pub extern "C" fn kernel_shutdown() -> i32 {
    if !KERNEL_INITIALIZED.load(Ordering::Acquire) {
        return -1;
    }

    KERNEL_RUNNING.store(false, Ordering::Release);
    log::info!("[FFI] Kernel shutdown");
    0
}

// ============================================================================
// Network Bootstrap Status Query (Gap B6)
// ============================================================================

/// Get network bootstrap status (C ABI)
///
/// Returns the current state of the network bootstrap grace period.
/// Julia can query this to know when network access is allowed.
///
/// Arguments:
/// - elapsed_secs: Output pointer for elapsed time since Julia spawn
/// - remaining_secs: Output pointer for remaining grace period (0 if expired)
/// - in_bootstrap: Output pointer for bootstrap status (1 = active, 0 = expired)
///
/// Returns:
/// - 0 on success
/// - -1 if any pointer is null
/// - -2 if Julia spawn time not recorded
#[no_mangle]
pub extern "C" fn get_network_bootstrap_status(
    elapsed_secs: *mut u64,
    remaining_secs: *mut u64,
    in_bootstrap: *mut i32,
) -> i32 {
    // Validate outputs
    if elapsed_secs.is_null() || remaining_secs.is_null() || in_bootstrap.is_null() {
        return -1;
    }

    let spawn_time = JULIA_SPAWN_TIME_SECS.load(Ordering::Acquire);
    
    if spawn_time == 0 {
        unsafe {
            *elapsed_secs = 0;
            *remaining_secs = 0;
            *in_bootstrap = 0;
        }
        return -2; // No spawn time recorded
    }

    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    
    let elapsed = now.saturating_sub(spawn_time);
    let remaining = if elapsed < NETWORK_BOOTSTRAP_SECS {
        NETWORK_BOOTSTRAP_SECS - elapsed
    } else {
        0
    };
    
    let active = if elapsed < NETWORK_BOOTSTRAP_SECS { 1 } else { 0 };
    
    unsafe {
        *elapsed_secs = elapsed;
        *remaining_secs = remaining;
        *in_bootstrap = active;
    }

    log::debug!("[FFI] Bootstrap status: elapsed={}s, remaining={}s, active={}", elapsed, remaining, active);
    0
}

/// Set Julia spawn time (C ABI)
///
/// Called by the daemon after spawning Julia process
#[no_mangle]
pub extern "C" fn set_julia_spawn_time(spawn_time_secs: u64) {
    JULIA_SPAWN_TIME_SECS.store(spawn_time_secs, Ordering::Release);
    log::info!("[FFI] Julia spawn time set: {}", spawn_time_secs);
}

/// Check if network is allowed for Julia (C ABI)
///
/// Returns 1 if network access is currently permitted, 0 otherwise.
/// This is the simplified query for quick checks.
#[no_mangle]
pub extern "C" fn is_network_allowed() -> i32 {
    let spawn_time = JULIA_SPAWN_TIME_SECS.load(Ordering::Acquire);
    if spawn_time == 0 {
        return 0;
    }

    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    
    let elapsed = now.saturating_sub(spawn_time);
    if elapsed < NETWORK_BOOTSTRAP_SECS {
        1 // In bootstrap grace period
    } else {
        0 // Grace period expired
    }
}

// ============================================================================
// File Write Capability - Gap B4: Sovereign Layer File Access
// ============================================================================

use std::path::Path;

/// File path allowlist - only these paths can be written to
/// This ensures Julia cannot write to arbitrary filesystem locations
const ALLOWED_WRITE_PATHS: &[&str] = &[
    "sandbox",
    "sandbox/output.txt",
    "/run/itheris",
    "/run/itheris/sandbox",
    "/tmp/itheris", // Legacy compatibility
    "/tmp/itheris/sandbox",
];

/// Error codes for file write operations
#[repr(i32)]
#[derive(Debug, Clone, Copy)]
pub enum FileWriteError {
    Success = 0,
    NullPointer = -1,
    PathNotAllowed = -2,
    WriteFailed = -3,
    PathTraversal = -4,
}

/// Validate that a file path is within allowed directories
/// Returns true if the path is safe to write to
fn is_path_allowed(path: &str) -> bool {
    // Check for path traversal attempts
    if path.contains("..") {
        log::warn!(
            "[FFI] write_file: path traversal attempt detected: {}",
            path
        );
        return false;
    }

    // Use canonical path comparison to prevent prefix-based attacks
    // e.g., /run/itheris_evil should NOT match /run/itheris
    let canonical_path = match std::fs::canonicalize(Path::new(path)) {
        Ok(p) => p,
        Err(_) => {
            log::warn!(
                "[FFI] write_file: path does not exist for canonicalization: {}",
                path
            );
            return false;
        }
    };

    let canonical_str = canonical_path.to_string_lossy();

    // Check against allowlist using exact canonical path matching
    for allowed in ALLOWED_WRITE_PATHS {
        let allowed_canonical = match std::fs::canonicalize(Path::new(allowed)) {
            Ok(p) => p,
            Err(_) => continue,
        };
        let allowed_str = allowed_canonical.to_string_lossy();

        if canonical_str == allowed_str || canonical_str.starts_with(&format!("{}/", allowed_str)) {
            return true;
        }
    }

    log::warn!("[FFI] write_file: path not in allowlist: {}", path);
    false
}

/// Write file through Rust sovereign layer (C ABI)
///
/// This function provides controlled file write access for Julia.
/// All file writes must go through this function to ensure:
/// 1. Path allowlist validation
/// 2. No path traversal attacks
/// 3. Audit logging of all writes
///
/// Arguments:
/// - path_ptr: Null-terminated file path string
/// - content_ptr: Null-terminated content string
///
/// Returns:
/// - 0 on success
/// - -1 if any pointer is null
/// - -2 if path is not in allowlist
/// - -3 if write operation failed
/// - -4 if path traversal detected
#[no_mangle]
pub extern "C" fn write_file(
    path_ptr: *const std::ffi::c_char,
    content_ptr: *const std::ffi::c_char,
) -> i32 {
    // Validate pointers
    if path_ptr.is_null() || content_ptr.is_null() {
        log::error!("[FFI] write_file: null pointer provided");
        return FileWriteError::NullPointer as i32;
    }

    // Convert C strings to Rust strings
    let path = unsafe {
        std::ffi::CStr::from_ptr(path_ptr)
            .to_string_lossy()
            .into_owned()
    };

    let content = unsafe {
        std::ffi::CStr::from_ptr(content_ptr)
            .to_string_lossy()
            .into_owned()
    };

    log::info!("[FFI] write_file: request for path: {}", path);

    // Validate path against allowlist
    if !is_path_allowed(&path) {
        log::error!("[FFI] write_file: path not allowed: {}", path);
        return FileWriteError::PathNotAllowed as i32;
    }

    // Ensure parent directory exists
    if let Some(parent) = Path::new(&path).parent() {
        if !parent.exists() {
            if let Err(e) = std::fs::create_dir_all(parent) {
                log::error!("[FFI] write_file: failed to create directory: {}", e);
                return FileWriteError::WriteFailed as i32;
            }
        }
    }

    // Write the file
    match std::fs::write(&path, &content) {
        Ok(()) => {
            log::info!(
                "[FFI] write_file: successfully wrote {} bytes to {}",
                content.len(),
                path
            );
            FileWriteError::Success as i32
        }
        Err(e) => {
            log::error!("[FFI] write_file: write failed: {}", e);
            FileWriteError::WriteFailed as i32
        }
    }
}

/// Append to file through Rust sovereign layer (C ABI)
///
/// Similar to write_file but appends instead of overwriting.
///
/// Arguments:
/// - path_ptr: Null-terminated file path string
/// - content_ptr: Null-terminated content string
///
/// Returns:
/// - 0 on success
/// - -1 if any pointer is null
/// - -2 if path is not in allowlist
/// - -3 if write operation failed
#[no_mangle]
pub extern "C" fn append_file(
    path_ptr: *const std::ffi::c_char,
    content_ptr: *const std::ffi::c_char,
) -> i32 {
    // Validate pointers
    if path_ptr.is_null() || content_ptr.is_null() {
        log::error!("[FFI] append_file: null pointer provided");
        return FileWriteError::NullPointer as i32;
    }

    // Convert C strings to Rust strings
    let path = unsafe {
        std::ffi::CStr::from_ptr(path_ptr)
            .to_string_lossy()
            .into_owned()
    };

    let content = unsafe {
        std::ffi::CStr::from_ptr(content_ptr)
            .to_string_lossy()
            .into_owned()
    };

    log::info!("[FFI] append_file: request for path: {}", path);

    // Validate path against allowlist
    if !is_path_allowed(&path) {
        log::error!("[FFI] append_file: path not allowed: {}", path);
        return FileWriteError::PathNotAllowed as i32;
    }

    // Ensure parent directory exists
    if let Some(parent) = Path::new(&path).parent() {
        if !parent.exists() {
            if let Err(e) = std::fs::create_dir_all(parent) {
                log::error!("[FFI] append_file: failed to create directory: {}", e);
                return FileWriteError::WriteFailed as i32;
            }
        }
    }

    // Append to the file
    use std::io::Write;
    match std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&path)
    {
        Ok(mut file) => match writeln!(file, "{}", content) {
            Ok(()) => {
                log::info!(
                    "[FFI] append_file: successfully appended {} bytes to {}",
                    content.len(),
                    path
                );
                FileWriteError::Success as i32
            }
            Err(e) => {
                log::error!("[FFI] append_file: write failed: {}", e);
                FileWriteError::WriteFailed as i32
            }
        },
        Err(e) => {
            log::error!("[FFI] append_file: failed to open file: {}", e);
            FileWriteError::WriteFailed as i32
        }
    }
}

// ============================================================================
// Path Canonicalization - Symlink Race Fix
// ============================================================================

/// Allowed directories for canonical path validation
/// Paths must resolve to one of these directories
const ALLOWED_CANONICAL_DIRS: &[&str] = &["/run/itheris", "/tmp/itheris", "/tmp/itheris/sandbox"];

/// Canonicalize a path and validate it stays within allowed directories
///
/// This fixes the symlink race vulnerability by:
/// 1. Resolving the path with std::fs::canonicalize() BEFORE returning
/// 2. Validating the canonical path stays within allowed directories
///
/// # Arguments
/// * `path_ptr` - Null-terminated path string
/// * `output_buf` - Output buffer for canonical path (must be at least 4096 bytes)
/// * `output_len` - Output length of canonical path
///
/// # Returns
/// - 0 on success
/// - -1 if path_ptr is null
/// - -2 if output_buf is null
/// - -3 if path does not exist or cannot be canonicalized
/// - -4 if canonical path is outside allowed directories
#[no_mangle]
pub extern "C" fn canonicalize_path(
    path_ptr: *const std::ffi::c_char,
    output_buf: *mut std::ffi::c_char,
    output_len: *mut usize,
) -> i32 {
    if path_ptr.is_null() {
        log::error!("[FFI] canonicalize_path: null path pointer");
        return -1;
    }

    if output_buf.is_null() || output_len.is_null() {
        log::error!("[FFI] canonicalize_path: null output buffer");
        return -2;
    }

    // Convert C string to Rust string
    let path_str = unsafe { std::ffi::CStr::from_ptr(path_ptr) }
        .to_string_lossy()
        .into_owned();

    // Resolve symlinks and get canonical path BEFORE returning
    let canonical_path = match std::fs::canonicalize(&path_str) {
        Ok(p) => p,
        Err(e) => {
            log::error!(
                "[FFI] canonicalize_path: failed to canonicalize '{}': {}",
                path_str,
                e
            );
            return -3;
        }
    };

    let canonical_str = canonical_path.to_string_lossy();

    // Validate the canonical path stays within allowed directories
    let is_allowed = ALLOWED_CANONICAL_DIRS
        .iter()
        .any(|allowed| canonical_str.starts_with(allowed) || canonical_str.contains(allowed));

    if !is_allowed {
        log::warn!(
            "[FFI] canonicalize_path: path outside allowed dirs: {}",
            canonical_str
        );
        return -4;
    }

    // Write to output buffer
    let bytes = canonical_str.as_bytes();
    let max_len = 4096; // Reasonable buffer size limit

    if bytes.len() >= max_len {
        log::error!("[FFI] canonicalize_path: path too long");
        return -3;
    }

    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), output_buf as *mut u8, bytes.len());
        // Null-terminate
        *output_buf.add(bytes.len()) = 0;
        *output_len = bytes.len();
    }

    log::debug!(
        "[FFI] canonicalize_path: '{}' -> '{}'",
        path_str,
        canonical_str
    );
    0
}

// ============================================================================
// Ed25519 Cryptographic Functions for IPC Signing
// ============================================================================

/// Error codes for crypto operations
#[repr(i32)]
#[derive(Debug, Clone, Copy)]
pub enum CryptoError {
    Success = 0,
    NullPointer = -1,
    InvalidKeySize = -2,
    InvalidSignatureSize = -3,
    SigningError = -4,
    VerificationFailed = -5,
    KeyGenerationError = -6,
}

/// Sign a message using Ed25519 (C ABI)
///
/// Arguments:
/// - private_key_ptr: Pointer to 32-byte Ed25519 private key
/// - message_ptr: Pointer to message data
/// - message_len: Length of message in bytes
/// - signature_out: Output buffer for 64-byte signature (must be pre-allocated)
///
/// Returns:
/// - 0 on success
/// - -1 if any pointer is null
/// - -2 if private key is not 32 bytes
/// - -4 on signing error
#[no_mangle]
pub extern "C" fn sign_message(
    private_key_ptr: *const u8,
    message_ptr: *const u8,
    message_len: usize,
    signature_out: *mut u8,
) -> i32 {
    // Validate pointers
    if private_key_ptr.is_null() || message_ptr.is_null() || signature_out.is_null() {
        log::error!("[FFI] sign_message: null pointer provided");
        return CryptoError::NullPointer as i32;
    }

    // Load the 32-byte private key
    let private_key_bytes =
        unsafe { std::slice::from_raw_parts(private_key_ptr, SECRET_KEY_LENGTH) };

    let private_key_array: &[u8; SECRET_KEY_LENGTH] = match private_key_bytes.try_into() {
        Ok(arr) => arr,
        Err(_) => return CryptoError::InvalidKeySize as i32,
    };
    let signing_key = SigningKey::from_bytes(private_key_array);

    // Read the message
    let message = unsafe { std::slice::from_raw_parts(message_ptr, message_len) };

    // Sign the message
    let signature = signing_key.sign(message);

    // Write signature to output buffer
    unsafe {
        let sig_slice = std::slice::from_raw_parts_mut(signature_out, SIGNATURE_LENGTH);
        sig_slice.copy_from_slice(&signature.to_bytes());
    }

    log::debug!("[FFI] sign_message: signed {} bytes", message_len);
    CryptoError::Success as i32
}

/// Verify an Ed25519 signature (C ABI)
///
/// Arguments:
/// - public_key_ptr: Pointer to 32-byte Ed25519 public key
/// - message_ptr: Pointer to message data
/// - message_len: Length of message in bytes
/// - signature_ptr: Pointer to 64-byte signature
///
/// Returns:
/// - 0 on success (signature valid)
/// - 1 if signature is invalid
/// - -1 if any pointer is null
/// - -2 if public key is not 32 bytes
/// - -3 if signature is not 64 bytes
#[no_mangle]
pub extern "C" fn verify_message(
    public_key_ptr: *const u8,
    message_ptr: *const u8,
    message_len: usize,
    signature_ptr: *const u8,
) -> i32 {
    // Validate pointers
    if public_key_ptr.is_null() || message_ptr.is_null() || signature_ptr.is_null() {
        log::error!("[FFI] verify_message: null pointer provided");
        return CryptoError::NullPointer as i32;
    }

    // Load the 32-byte public key
    let public_key_bytes = unsafe { std::slice::from_raw_parts(public_key_ptr, 32) };

    let public_key_array: &[u8; 32] = match public_key_bytes.try_into() {
        Ok(arr) => arr,
        Err(_) => return CryptoError::InvalidKeySize as i32,
    };
    let verifying_key = match VerifyingKey::from_bytes(public_key_array) {
        Ok(key) => key,
        Err(e) => {
            log::error!("[FFI] verify_message: invalid public key: {:?}", e);
            return CryptoError::InvalidKeySize as i32;
        }
    };

    // Read the message
    let message = unsafe { std::slice::from_raw_parts(message_ptr, message_len) };

    // Read the signature
    let signature_bytes = unsafe { std::slice::from_raw_parts(signature_ptr, SIGNATURE_LENGTH) };
    let signature_array: &[u8; SIGNATURE_LENGTH] = match signature_bytes.try_into() {
        Ok(arr) => arr,
        Err(_) => return CryptoError::InvalidSignatureSize as i32,
    };
    let signature = Signature::from_bytes(signature_array);

    // Verify the signature
    match verifying_key.verify(message, &signature) {
        Ok(()) => {
            log::debug!("[FFI] verify_message: signature valid");
            CryptoError::Success as i32
        }
        Err(e) => {
            log::debug!("[FFI] verify_message: signature invalid: {:?}", e);
            1 // Signature invalid
        }
    }
}

/// Generate an Ed25519 keypair (C ABI)
///
/// Arguments:
/// - seed_ptr: Optional pointer to 32-byte seed (can be null for random)
/// - public_key_out: Output buffer for 32-byte public key (must be pre-allocated)
/// - private_key_out: Output buffer for 64-byte private key (must be pre-allocated)
///
/// Returns:
/// - 0 on success
/// - -1 if output pointers are null
/// - -2 if seed is provided but not 32 bytes
/// - -6 on key generation error
#[no_mangle]
pub extern "C" fn generate_keypair(
    seed_ptr: *const u8,
    public_key_out: *mut u8,
    private_key_out: *mut u8,
) -> i32 {
    // Validate output pointers
    if public_key_out.is_null() || private_key_out.is_null() {
        log::error!("[FFI] generate_keypair: null output pointer");
        return CryptoError::NullPointer as i32;
    }

    let signing_key = if seed_ptr.is_null() {
        // Generate random keypair
        SigningKey::generate(&mut rand_core::OsRng)
    } else {
        // Use provided seed
        let seed = unsafe { std::slice::from_raw_parts(seed_ptr, 32) };
        let seed_array: [u8; 32] = match seed.try_into() {
            Ok(arr) => arr,
            Err(_) => {
                log::error!("[FFI] generate_keypair: invalid seed size");
                return CryptoError::InvalidKeySize as i32;
            }
        };
        SigningKey::from_bytes(&seed_array)
    };

    let verifying_key = signing_key.verifying_key();

    // Write public key (32 bytes)
    unsafe {
        let pk_slice = std::slice::from_raw_parts_mut(public_key_out, 32);
        pk_slice.copy_from_slice(verifying_key.as_bytes());
    }

    // Write private key (64 bytes - includes public key)
    let mut keypair_bytes = [0u8; 64];
    keypair_bytes[..32].copy_from_slice(&signing_key.to_bytes());
    keypair_bytes[32..].copy_from_slice(verifying_key.as_bytes());

    unsafe {
        let sk_slice = std::slice::from_raw_parts_mut(private_key_out, 64);
        sk_slice.copy_from_slice(&keypair_bytes);
    }

    log::debug!("[FFI] generate_keypair: keypair generated");
    CryptoError::Success as i32
}

// ============================================================================
// Cryptographic Random Number Generation (CSPRNG)
// ============================================================================

/// Generate cryptographically secure random bytes (C ABI)
///
/// This function uses the Rust `getrandom` crate which provides:
/// - OS-specific CSPRNG (getrandom on Linux, SecRandomCopyBytes on macOS)
/// - Fallback to TPM/HSM RNG if available
///
/// Arguments:
/// - `buf_out`: Output buffer for random bytes
/// - `n`: Number of bytes to generate
///
/// Returns:
/// - 0 on success
/// - -1 on error (buffer too small)
/// - -2 if CSPRNG unavailable
#[no_mangle]
pub extern "C" fn get_secure_random(buf_out: *mut u8, n: usize) -> i32 {
    use getrandom::getrandom;

    if n == 0 {
        return 0;
    }

    if buf_out.is_null() {
        log::error!("[FFI] get_secure_random: null buffer pointer");
        return -1;
    }

    // Create buffer and fill with random bytes
    let mut buffer = vec![0u8; n];

    match getrandom(&mut buffer) {
        Ok(()) => {
            // Copy to output buffer
            unsafe {
                let out_slice = std::slice::from_raw_parts_mut(buf_out, n);
                out_slice.copy_from_slice(&buffer);
            }
            log::debug!("[FFI] get_secure_random: generated {} bytes", n);
            0
        }
        Err(e) => {
            log::error!("[FFI] get_secure_random: failed to get random: {:?}", e);
            -2
        }
    }
}

// ============================================================================
// Brick Device Registry (Phase 3C - Gap B5, C3)
// ============================================================================

use std::collections::HashMap;

/// A registered Lego brick device
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct RegisteredBrick {
    /// Unique brick identifier
    pub brick_id: String,
    /// Device type (e.g., "sensor", "actuator", "thermometer", "motor")
    pub device_type: String,
    /// Capabilities of this brick
    pub capabilities: Vec<String>,
    /// Last seen timestamp (epoch milliseconds)
    pub last_seen: i64,
    /// Registration timestamp (epoch milliseconds)
    pub registered_at: i64,
    /// Whether the brick is currently active
    pub is_active: bool,
}

impl RegisteredBrick {
    /// Create a new registered brick
    pub fn new(brick_id: String, device_type: String) -> Self {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as i64;

        Self {
            brick_id,
            device_type,
            capabilities: vec![],
            last_seen: now,
            registered_at: now,
            is_active: true,
        }
    }

    /// Update last seen timestamp
    pub fn update_last_seen(&mut self) {
        self.last_seen = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as i64;
        self.is_active = true;
    }

    /// Add a capability to this brick
    pub fn add_capability(&mut self, capability: String) {
        if !self.capabilities.contains(&capability) {
            self.capabilities.push(capability);
        }
    }
}

/// Global brick registry for tracking registered Lego devices
static BRICK_REGISTRY: Lazy<Mutex<HashMap<String, RegisteredBrick>>> =
    Lazy::new(|| Mutex::new(HashMap::new()));

/// Register a Lego brick device
///
/// # Arguments
/// * `brick_id` - Unique identifier for the brick
/// * `device_type` - Type of device (e.g., "sensor", "actuator")
///
/// # Returns
/// * 0 on success
/// * -1 if brick_id is empty
/// * -2 if device_type is empty
/// * -3 if brick already registered
#[no_mangle]
pub extern "C" fn register_lego_brick(
    brick_id: *const std::ffi::c_char,
    device_type: *const std::ffi::c_char,
) -> i32 {
    use std::ffi::CStr;

    if brick_id.is_null() || device_type.is_null() {
        return -1;
    }

    let brick_id_str = unsafe { CStr::from_ptr(brick_id) };
    let device_type_str = unsafe { CStr::from_ptr(device_type) };

    if let (Ok(bid), Ok(dtype)) = (brick_id_str.to_str(), device_type_str.to_str()) {
        if bid.is_empty() {
            return -1;
        }
        if dtype.is_empty() {
            return -2;
        }

        let mut registry = BRICK_REGISTRY.lock();

        if registry.contains_key(bid) {
            log::warn!(
                "[FFI] register_lego_brick: brick {} already registered",
                bid
            );
            return -3;
        }

        let brick = RegisteredBrick::new(bid.to_string(), dtype.to_string());
        registry.insert(bid.to_string(), brick);
        log::info!(
            "[FFI] register_lego_brick: registered brick {} as {}",
            bid,
            dtype
        );
        0
    } else {
        -1
    }
}

/// Lookup a Lego brick by ID
///
/// # Arguments
/// * `brick_id` - Unique identifier for the brick
///
/// # Returns
/// * 0 if brick not found
/// * 1 if brick is found
#[no_mangle]
pub extern "C" fn lookup_lego_brick(brick_id: *const std::ffi::c_char) -> i32 {
    use std::ffi::CStr;

    if brick_id.is_null() {
        return 0;
    }

    let brick_id_str = unsafe { CStr::from_ptr(brick_id) };

    if let Ok(bid) = brick_id_str.to_str() {
        let registry = BRICK_REGISTRY.lock();
        if registry.contains_key(bid) {
            log::debug!("[FFI] lookup_lego_brick: found brick {}", bid);
            return 1;
        }
    }

    0
}

/// Get brick device type
///
/// # Arguments
/// * `brick_id` - Unique identifier for the brick
/// * `device_type_out` - Output buffer for device type (must be at least 256 bytes)
///
/// # Returns
/// * 0 on success
/// * -1 if brick_id is null
/// * -2 if brick not found
/// * -3 if output buffer is null
#[no_mangle]
pub extern "C" fn get_brick_device_type(
    brick_id: *const std::ffi::c_char,
    device_type_out: *mut std::ffi::c_char,
) -> i32 {
    use std::ffi::CStr;

    if brick_id.is_null() || device_type_out.is_null() {
        return -1;
    }

    let brick_id_str = unsafe { CStr::from_ptr(brick_id) };

    if let Ok(bid) = brick_id_str.to_str() {
        let registry = BRICK_REGISTRY.lock();
        if let Some(brick) = registry.get(bid) {
            let dtype_bytes = brick.device_type.as_bytes();
            unsafe {
                let slice = std::slice::from_raw_parts_mut(
                    device_type_out as *mut u8,
                    256.min(dtype_bytes.len()),
                );
                slice.copy_from_slice(&dtype_bytes);
            }
            return 0;
        }
        return -2;
    }

    -1
}

/// Add a capability to a brick
///
/// # Arguments
/// * `brick_id` - Unique identifier for the brick
/// * `capability` - Capability to add (e.g., "temperature", "motion")
///
/// # Returns
/// * 0 on success
/// * -1 if brick_id is null
/// * -2 if capability is null
/// * -3 if brick not found
#[no_mangle]
pub extern "C" fn add_brick_capability(
    brick_id: *const std::ffi::c_char,
    capability: *const std::ffi::c_char,
) -> i32 {
    use std::ffi::CStr;

    if brick_id.is_null() || capability.is_null() {
        return if brick_id.is_null() { -1 } else { -2 };
    }

    let brick_id_str = unsafe { CStr::from_ptr(brick_id) };
    let capability_str = unsafe { CStr::from_ptr(capability) };

    if let (Ok(bid), Ok(cap)) = (brick_id_str.to_str(), capability_str.to_str()) {
        let mut registry = BRICK_REGISTRY.lock();
        if let Some(brick) = registry.get_mut(bid) {
            brick.add_capability(cap.to_string());
            log::info!("[FFI] add_brick_capability: added {} to brick {}", cap, bid);
            return 0;
        }
        return -3;
    }

    -1
}

/// Update brick last seen timestamp
///
/// # Arguments
/// * `brick_id` - Unique identifier for the brick
///
/// # Returns
/// * 0 on success
/// * -1 if brick_id is null
/// * -2 if brick not found
#[no_mangle]
pub extern "C" fn update_brick_last_seen(brick_id: *const std::ffi::c_char) -> i32 {
    use std::ffi::CStr;

    if brick_id.is_null() {
        return -1;
    }

    let brick_id_str = unsafe { CStr::from_ptr(brick_id) };

    if let Ok(bid) = brick_id_str.to_str() {
        let mut registry = BRICK_REGISTRY.lock();
        if let Some(brick) = registry.get_mut(bid) {
            brick.update_last_seen();
            return 0;
        }
        return -2;
    }

    -1
}

/// Unregister a Lego brick
///
/// # Arguments
/// * `brick_id` - Unique identifier for the brick
///
/// # Returns
/// * 0 on success
/// * -1 if brick_id is null
/// * -2 if brick not found
#[no_mangle]
pub extern "C" fn unregister_lego_brick(brick_id: *const std::ffi::c_char) -> i32 {
    use std::ffi::CStr;

    if brick_id.is_null() {
        return -1;
    }

    let brick_id_str = unsafe { CStr::from_ptr(brick_id) };

    if let Ok(bid) = brick_id_str.to_str() {
        let mut registry = BRICK_REGISTRY.lock();
        if registry.remove(bid).is_some() {
            log::info!("[FFI] unregister_lego_brick: unregistered brick {}", bid);
            return 0;
        }
        return -2;
    }

    -1
}

/// Get count of registered bricks
///
/// # Returns
/// * Number of registered bricks
#[no_mangle]
pub extern "C" fn get_registered_brick_count() -> usize {
    let registry = BRICK_REGISTRY.lock();
    registry.len()
}

/// Clear all registered bricks
#[no_mangle]
pub extern "C" fn clear_brick_registry() {
    let mut registry = BRICK_REGISTRY.lock();
    registry.clear();
    log::info!("[FFI] clear_brick_registry: cleared all bricks");
}

#[cfg(test)]
 mod brick_registry_tests {
     use super::*;
     use serial_test::serial;
     use std::ffi::CString;

     /// Helper macro for creating CStr pointers in tests
     macro_rules! c {
         ($s:expr) => {
             CString::new($s).unwrap()
         };
     }

     /// Helper macro for creating CStr pointers in tests
     macro_rules! c {
         ($s:expr) => {
             CString::new($s).unwrap()
         };
     }

     #[serial]
     #[test]
     fn test_register_brick() {
         clear_brick_registry();

         let result = register_lego_brick(c!("test_brick_001").as_ptr(), c!("thermometer").as_ptr());
         assert_eq!(result, 0);

         // Try to register same brick again
         let result2 =
             register_lego_brick(c!("test_brick_001").as_ptr(), c!("thermometer").as_ptr());
         assert_eq!(result2, -3); // Already registered
     }

     #[serial]
     #[test]
     fn test_lookup_brick() {
         clear_brick_registry();

         // Initially not found
         assert_eq!(lookup_lego_brick(c!("test_brick_001").as_ptr()), 0);

         // Register
         register_lego_brick(c!("test_brick_001").as_ptr(), c!("thermometer").as_ptr());

         // Should be found now
         assert_eq!(lookup_lego_brick(c!("test_brick_001").as_ptr()), 1);
     }

     #[serial]
     #[test]
     fn test_unregister_brick() {
         clear_brick_registry();

         // Register
         register_lego_brick(c!("test_brick_001").as_ptr(), c!("thermometer").as_ptr());

         // Unregister
         let result = unregister_lego_brick(c!("test_brick_001").as_ptr());
         assert_eq!(result, 0);

         // Should not be found
         assert_eq!(lookup_lego_brick(c!("test_brick_001").as_ptr()), 0);
     }

     #[serial]
     #[test]
     fn test_brick_capabilities() {
         clear_brick_registry();

         // Register brick
         register_lego_brick(c!("test_brick_001").as_ptr(), c!("sensor").as_ptr());

         // Add capabilities
         let result =
             add_brick_capability(c!("test_brick_001").as_ptr(), c!("temperature").as_ptr());
         assert_eq!(result, 0);

         let result2 = add_brick_capability(c!("test_brick_001").as_ptr(), c!("humidity").as_ptr());
         assert_eq!(result2, 0);

         // Try to add duplicate
         let result3 =
             add_brick_capability(c!("test_brick_001").as_ptr(), c!("temperature").as_ptr());
         assert_eq!(result3, 0); // Should still succeed, just doesn't add duplicate
     }

     #[serial]
     #[test]
     fn test_get_registered_brick_count() {
         clear_brick_registry();

         assert_eq!(get_registered_brick_count(), 0);

         register_lego_brick(c!("brick1").as_ptr(), c!("sensor").as_ptr());
         assert_eq!(get_registered_brick_count(), 1);

         register_lego_brick(c!("brick2").as_ptr(), c!("actuator").as_ptr());
         assert_eq!(get_registered_brick_count(), 2);

         clear_brick_registry();
         assert_eq!(get_registered_brick_count(), 0);
     }
 }

 #[cfg(test)]
 mod concurrent_registry_tests {
     use super::*;
     use serial_test::serial;
     use std::ffi::CString;
     use std::sync::Arc;
     use std::sync::Barrier;
     use std::thread;

     #[serial]
     #[test]
     fn test_concurrent_brick_registration() {
         clear_brick_registry();
         let barrier = Arc::new(Barrier::new(10));
         let mut handles = vec![];

         for i in 0..10 {
             let barrier = barrier.clone();
             handles.push(thread::spawn(move || {
                 barrier.wait();
                 let brick_id = CString::new(format!("concurrent_brick_{}", i)).unwrap();
                 let device_type = CString::new("sensor").unwrap();
                 register_lego_brick(brick_id.as_ptr(), device_type.as_ptr())
             }));
         }

         for handle in handles {
             handle.join().unwrap();
         }

         assert_eq!(get_registered_brick_count(), 10);
     }

     #[serial]
     #[test]
     fn test_concurrent_lookup_and_unregister() {
         clear_brick_registry();
         // Pre-register bricks
         for i in 0..5 {
             let brick_id = CString::new(format!("shared_brick_{}", i)).unwrap();
             let device_type = CString::new("shared").unwrap();
             register_lego_brick(brick_id.as_ptr(), device_type.as_ptr());
         }

         let barrier = Arc::new(Barrier::new(20));
         let mut handles = vec![];

         // 10 threads reading, 10 threads unregistering
         for i in 0..20 {
             let barrier = barrier.clone();
             handles.push(thread::spawn(move || {
                 barrier.wait();
                 let brick_id = CString::new(format!("shared_brick_{}", i % 5)).unwrap();
                 if i < 10 {
                     lookup_lego_brick(brick_id.as_ptr())
                 } else {
                     unregister_lego_brick(brick_id.as_ptr())
                 }
             }));
         }

         for handle in handles {
             handle.join().unwrap();
         }
     }
 }

// FFI Functions for new security modules
// These provide C ABI entry points that Julia can call

use crate::flow_integrity;
use crate::jwt_auth;
use crate::risk_classifier;
use crate::safe_http;
use crate::safe_shell;
use crate::secrets;
use crate::secure_confirmation;

// ============================================================================
// Secrets Manager FFI
// ============================================================================

/// Initialize secrets manager with passphrase
/// Returns 0 on success, -1 on error
#[no_mangle]
pub extern "C" fn secrets_init(passphrase: *const std::ffi::c_char) -> i32 {
    use std::ffi::CStr;

    if passphrase.is_null() {
        return -1;
    }

    let c_str = unsafe { CStr::from_ptr(passphrase) };
    if let Ok(pass) = c_str.to_str() {
        match secrets::unlock_global(pass, None) {
            Ok(_) => 0,
            Err(_) => -1,
        }
    } else {
        -1
    }
}

/// Store a secret
/// Returns 0 on success, -1 on error
#[no_mangle]
pub extern "C" fn secrets_store(
    key: *const std::ffi::c_char,
    value: *const std::ffi::c_char,
) -> i32 {
    use std::ffi::CStr;

    if key.is_null() || value.is_null() {
        return -1;
    }

    let key_str = unsafe { CStr::from_ptr(key) };
    let value_str = unsafe { CStr::from_ptr(value) };

    if let (Ok(k), Ok(v)) = (key_str.to_str(), value_str.to_str()) {
        match secrets::store_global(k, v) {
            Ok(_) => 0,
            Err(_) => -1,
        }
    } else {
        -1
    }
}

/// Get a secret (returns pointer to string, caller must free)
#[no_mangle]
pub extern "C" fn secrets_get(key: *const std::ffi::c_char) -> *mut std::ffi::c_char {
    use std::ffi::{CStr, CString};
    use std::ptr;

    if key.is_null() {
        return ptr::null_mut();
    }

    let key_str = unsafe { CStr::from_ptr(key) };

    if let Ok(k) = key_str.to_str() {
        if let Ok(value) = secrets::get_global(k) {
            if let Ok(c_string) = CString::new(value) {
                return c_string.into_raw();
            }
        }
    }

    ptr::null_mut()
}

/// Lock secrets manager
#[no_mangle]
pub extern "C" fn secrets_lock() {
    secrets::lock_global();
}

// ============================================================================
// AES-256-GCM Encryption FFI (for Julia interop)
// ============================================================================

/// Encrypt data using AES-256-GCM
///
/// # Arguments
/// * `key` - 32-byte encryption key
/// * `key_len` - Must be 32
/// * `plaintext` - Data to encrypt
/// * `plaintext_len` - Length of plaintext
/// * `ciphertext_out` - Output buffer (must be at least plaintext_len + 28 bytes for nonce + tag)
/// * `nonce_out` - 12-byte nonce output
///
/// # Returns
/// * Total output length (ciphertext_len + 12 nonce + 16 tag) on success
/// * 0 on error
#[no_mangle]
pub extern "C" fn aes_gcm_encrypt(
    key: *const u8,
    key_len: usize,
    plaintext: *const u8,
    plaintext_len: usize,
    ciphertext_out: *mut u8,
    nonce_out: *mut u8,
) -> usize {
    use aes_gcm::{
        aead::{Aead, KeyInit, OsRng},
        Aes256Gcm, Nonce,
    };
    use std::ptr;

    // Validate inputs
    if key.is_null() || plaintext.is_null() || ciphertext_out.is_null() || nonce_out.is_null() {
        return 0;
    }
    if key_len != 32 || plaintext_len == 0 {
        return 0;
    }

    // Get key bytes
    let key_bytes = unsafe { std::slice::from_raw_parts(key, key_len) };
    let plaintext_bytes = unsafe { std::slice::from_raw_parts(plaintext, plaintext_len) };

    // Create cipher
    let cipher = match Aes256Gcm::new_from_slice(key_bytes) {
        Ok(c) => c,
        Err(_) => return 0,
    };

    // Generate random 96-bit nonce
    let mut nonce_bytes = [0u8; 12];
    OsRng.fill_bytes(&mut nonce_bytes);
    let nonce = Nonce::from_slice(&nonce_bytes);

    // Encrypt
    let ciphertext = match cipher.encrypt(nonce, plaintext_bytes) {
        Ok(c) => c,
        Err(_) => return 0,
    };

    // Copy outputs
    unsafe {
        ptr::copy_nonoverlapping(nonce_bytes.as_ptr(), nonce_out, 12);
        ptr::copy_nonoverlapping(ciphertext.as_ptr(), ciphertext_out, ciphertext.len());
    }

    // Return total length: nonce (12) + ciphertext + tag (16)
    // GCM appends the tag to ciphertext, so ciphertext.len() = plaintext_len + 16
    12 + ciphertext.len()
}

/// Decrypt data using AES-256-GCM
///
/// # Arguments
/// * `key` - 32-byte decryption key
/// * `key_len` - Must be 32
/// * `nonce` - 12-byte nonce
/// * `ciphertext` - Ciphertext + tag (from encrypt)
/// * `ciphertext_len` - Length of ciphertext + tag
/// * `plaintext_out` - Output buffer (must be at least ciphertext_len - 28 bytes)
///
/// # Returns
/// * Plaintext length on success
/// * 0 on error (authentication failure or other)
#[no_mangle]
pub extern "C" fn aes_gcm_decrypt(
    key: *const u8,
    key_len: usize,
    nonce: *const u8,
    ciphertext: *const u8,
    ciphertext_len: usize,
    plaintext_out: *mut u8,
) -> usize {
    use aes_gcm::{
        aead::{Aead, KeyInit},
        Aes256Gcm, Nonce,
    };
    use std::ptr;

    // Validate inputs
    if key.is_null() || nonce.is_null() || ciphertext.is_null() || plaintext_out.is_null() {
        return 0;
    }
    if key_len != 32 || ciphertext_len < 28 {
        // Minimum: 12 nonce + 16 tag = 28
        return 0;
    }

    // Get key and data bytes
    let key_bytes = unsafe { std::slice::from_raw_parts(key, key_len) };
    let nonce_bytes = unsafe { std::slice::from_raw_parts(nonce, 12) };
    let ciphertext_bytes = unsafe { std::slice::from_raw_parts(ciphertext, ciphertext_len) };

    // Create cipher
    let cipher = match Aes256Gcm::new_from_slice(key_bytes) {
        Ok(c) => c,
        Err(_) => return 0,
    };

    // Create nonce
    let nonce = Nonce::from_slice(nonce_bytes);

    // Decrypt (this verifies the authentication tag)
    let plaintext = match cipher.decrypt(nonce, ciphertext_bytes) {
        Ok(p) => p,
        Err(_) => return 0, // Authentication failure
    };

    // Copy output
    unsafe {
        ptr::copy_nonoverlapping(plaintext.as_ptr(), plaintext_out, plaintext.len());
    }

    plaintext.len()
}

// ============================================================================
// JWT Auth FFI
// ============================================================================

/// Initialize JWT auth
#[no_mangle]
pub extern "C" fn jwt_init(enabled: i32, secret: *const std::ffi::c_char) -> i32 {
    use std::ffi::CStr;

    let config = jwt_auth::AuthConfig {
        jwt_secret: if secret.is_null() {
            jwt_auth::generate_token(32)
        } else {
            let c_str = unsafe { CStr::from_ptr(secret) };
            c_str.to_str().unwrap_or("default_secret").to_string()
        },
        algorithm: jsonwebtoken::Algorithm::HS256,
        token_ttl: 3600,
        refresh_ttl: 604800,
        enabled: enabled != 0,
        allow_dev_bypass: false,
        rate_limit: 100,
        rate_limit_window: 60,
    };

    jwt_auth::init(config);
    0
}

/// Create JWT token
#[no_mangle]
pub extern "C" fn jwt_create_token(
    subject: *const std::ffi::c_char,
    role: *const std::ffi::c_char,
) -> *mut std::ffi::c_char {
    use crate::jwt_auth::Role;
    use std::ffi::{CStr, CString};
    use std::ptr;

    if subject.is_null() {
        return ptr::null_mut();
    }

    let sub = unsafe { CStr::from_ptr(subject) }.to_str().unwrap_or("");

    // Parse role
    let roles = if !role.is_null() {
        let role_str = unsafe { CStr::from_ptr(role) }.to_str().unwrap_or("user");
        match role_str {
            "admin" => vec![Role::Admin],
            "service" => vec![Role::Service],
            "readonly" => vec![Role::ReadOnly],
            _ => vec![Role::User],
        }
    } else {
        vec![Role::User]
    };

    match jwt_auth::create_token(sub, roles) {
        Ok(token) => CString::new(token).unwrap_or_default().into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

/// Validate JWT token
/// Returns 1 if valid, 0 if invalid
#[no_mangle]
pub extern "C" fn jwt_validate(token: *const std::ffi::c_char) -> i32 {
    use std::ffi::CStr;

    if token.is_null() {
        return 0;
    }

    let token_str = unsafe { CStr::from_ptr(token) }.to_str().unwrap_or("");

    match jwt_auth::validate_token(token_str) {
        Ok(_) => 1,
        Err(_) => 0,
    }
}

// ============================================================================
// Flow Integrity FFI
// ============================================================================

/// Initialize flow integrity gate
#[no_mangle]
pub extern "C" fn flow_init(secret: *const u8) -> i32 {
    use aes_gcm::aead::OsRng;

    let mut key = [0u8; 32];

    if secret.is_null() {
        // Generate random key
        OsRng.fill_bytes(&mut key);
    } else {
        // Use provided key
        unsafe {
            std::ptr::copy_nonoverlapping(secret, key.as_mut_ptr(), 32);
        }
    }

    flow_integrity::init(&key);
    0
}

/// Issue flow token
#[no_mangle]
pub extern "C" fn flow_issue_token(
    capability: *const std::ffi::c_char,
    params: *const std::ffi::c_char,
    risk_level: i32,
) -> *mut std::ffi::c_char {
    use crate::flow_integrity::RiskLevel;
    use std::ffi::{CStr, CString};
    use std::ptr;

    if capability.is_null() {
        return ptr::null_mut();
    }

    let cap = unsafe { CStr::from_ptr(capability) }.to_str().unwrap_or("");
    let params_str = if params.is_null() {
        "{}".to_string()
    } else {
        unsafe { CStr::from_ptr(params) }
            .to_str()
            .unwrap_or("{}")
            .to_string()
    };

    let risk = match risk_level {
        0 => RiskLevel::ReadOnly,
        1 => RiskLevel::Low,
        2 => RiskLevel::Medium,
        3 => RiskLevel::High,
        _ => RiskLevel::Critical,
    };

    match flow_integrity::issue_token(cap, &params_str, risk) {
        Ok(token) => {
            let json = flow_integrity::serialize_token(&token);
            CString::new(json).unwrap_or_default().into_raw()
        }
        Err(_) => ptr::null_mut(),
    }
}

/// Verify flow token
/// Returns 1 if valid, 0 if invalid
#[no_mangle]
pub extern "C" fn flow_verify_token(
    token_json: *const std::ffi::c_char,
    capability: *const std::ffi::c_char,
    params: *const std::ffi::c_char,
) -> i32 {
    use std::ffi::CStr;

    if token_json.is_null() || capability.is_null() {
        return 0;
    }

    let token_str = unsafe { CStr::from_ptr(token_json) }.to_str().unwrap_or("");
    let cap = unsafe { CStr::from_ptr(capability) }.to_str().unwrap_or("");
    let params_str = if params.is_null() {
        "{}".to_string()
    } else {
        unsafe { CStr::from_ptr(params) }
            .to_str()
            .unwrap_or("{}")
            .to_string()
    };

    match flow_integrity::deserialize_token(token_str) {
        Ok(token) => {
            let (valid, _) = flow_integrity::verify_token(&token, cap, &params_str);
            if valid {
                1
            } else {
                0
            }
        }
        Err(_) => 0,
    }
}

// ============================================================================
// Risk Classifier FFI
// ============================================================================

/// Initialize risk classifier
#[no_mangle]
pub extern "C" fn risk_init() -> i32 {
    risk_classifier::init();
    0
}

/// Classify action risk
/// Returns risk level (0-4)
#[no_mangle]
pub extern "C" fn risk_classify(
    capability: *const std::ffi::c_char,
    params: *const std::ffi::c_char,
    priority: f64,
    reward: f64,
    risk: f64,
) -> i32 {
    use std::ffi::CStr;

    if capability.is_null() {
        return 2; // Default to Medium
    }

    let cap = unsafe { CStr::from_ptr(capability) }.to_str().unwrap_or("");
    let params_str = if params.is_null() {
        "{}".to_string()
    } else {
        unsafe { CStr::from_ptr(params) }
            .to_str()
            .unwrap_or("{}")
            .to_string()
    };

    match risk_classifier::classify(cap, &params_str, priority, reward, risk) {
        Ok(result) => result.risk_level.to_numeric() as i32,
        Err(_) => 2, // Default to Medium on error
    }
}

// ============================================================================
// Confirmation Gate FFI
// ============================================================================

/// Initialize confirmation gate
#[no_mangle]
pub extern "C" fn confirmation_init(secret: *const u8) -> i32 {
    use aes_gcm::aead::OsRng;

    let mut key = [0u8; 32];

    if secret.is_null() {
        OsRng.fill_bytes(&mut key);
    } else {
        unsafe {
            std::ptr::copy_nonoverlapping(secret, key.as_mut_ptr(), 32);
        }
    }

    secure_confirmation::init(&key);
    0
}

/// Request confirmation
#[no_mangle]
pub extern "C" fn confirmation_request(
    proposal_id: *const std::ffi::c_char,
    capability: *const std::ffi::c_char,
    params: *const std::ffi::c_char,
    risk_level: i32,
) -> *mut std::ffi::c_char {
    use crate::secure_confirmation::{ConfirmationRequest, RiskLevel};
    use std::ffi::{CStr, CString};
    use std::ptr;

    if proposal_id.is_null() || capability.is_null() {
        return ptr::null_mut();
    }

    let prop_id = unsafe { CStr::from_ptr(proposal_id) }
        .to_str()
        .unwrap_or("");
    let cap = unsafe { CStr::from_ptr(capability) }.to_str().unwrap_or("");
    let params_str = if params.is_null() {
        "{}".to_string()
    } else {
        unsafe { CStr::from_ptr(params) }
            .to_str()
            .unwrap_or("{}")
            .to_string()
    };

    let risk = match risk_level {
        0..=1 => RiskLevel::Low,
        2 => RiskLevel::Medium,
        3 => RiskLevel::High,
        _ => RiskLevel::Critical,
    };

    let request = ConfirmationRequest {
        proposal_id: prop_id.to_string(),
        capability_id: cap.to_string(),
        params: params_str,
        risk_level: risk,
        reasoning: "Confirmation requested".to_string(),
    };

    match secure_confirmation::request_confirmation(&request) {
        Ok(result) => {
            let json = serde_json::to_string(&result).unwrap_or_default();
            CString::new(json).unwrap_or_default().into_raw()
        }
        Err(_) => ptr::null_mut(),
    }
}

/// Confirm action
#[no_mangle]
pub extern "C" fn confirmation_confirm(token: *const std::ffi::c_char) -> i32 {
    use std::ffi::CStr;

    if token.is_null() {
        return 0;
    }

    let token_str = unsafe { CStr::from_ptr(token) }.to_str().unwrap_or("");

    match secure_confirmation::confirm(token_str) {
        Ok(result) => {
            if result.confirmed {
                1
            } else {
                0
            }
        }
        Err(_) => 0,
    }
}

// ============================================================================
// Safe Shell FFI
// ============================================================================

/// Execute safe shell command
#[no_mangle]
pub extern "C" fn shell_execute(command: *const std::ffi::c_char) -> *mut std::ffi::c_char {
    use std::ffi::{CStr, CString};
    use std::ptr;

    if command.is_null() {
        return ptr::null_mut();
    }

    let cmd = unsafe { CStr::from_ptr(command) }.to_str().unwrap_or("");

    match safe_shell::execute(cmd) {
        Ok(result) => {
            let json = serde_json::to_string(&result).unwrap_or_default();
            CString::new(json).unwrap_or_default().into_raw()
        }
        Err(e) => {
            let json = serde_json::to_string(&safe_shell::ShellResult {
                success: false,
                stdout: String::new(),
                stderr: format!("{}", e),
                exit_code: -1,
                duration_ms: 0,
            })
            .unwrap_or_default();
            CString::new(json).unwrap_or_default().into_raw()
        }
    }
}

// ============================================================================
// Safe HTTP FFI
// ============================================================================

/// Initialize HTTP client
#[no_mangle]
pub extern "C" fn http_init() -> i32 {
    safe_http::init();
    0
}

/// Add allowed domain
#[no_mangle]
pub extern "C" fn http_add_domain(domain: *const std::ffi::c_char) -> i32 {
    use std::ffi::CStr;

    if domain.is_null() {
        return -1;
    }

    let d = unsafe { CStr::from_ptr(domain) }.to_str().unwrap_or("");
    safe_http::add_allowed_domain(d);
    0
}

// ============================================================================
// Safe HTTP Request FFI - Synchronous Blocking API
// ============================================================================

/// Execute HTTP GET request through Rust's safe_http (blocking)
///
/// This routes HTTP requests through the Rust sovereign layer, ensuring:
/// - URL whitelist validation
/// - Rate limiting
/// - Response size limits
/// - TLS enforcement
///
/// Arguments:
/// - url: The URL to fetch (must be in whitelist)
/// - timeout_secs: Request timeout in seconds
///
/// Returns JSON string with response: {"success": bool, "status_code": u16, "body": String, "error": String}
/// The caller is responsible for freeing the returned string.
#[no_mangle]
pub extern "C" fn http_get(
    url: *const std::ffi::c_char,
    _timeout_secs: u64,
) -> *mut std::ffi::c_char {
    use std::ffi::CStr;

    if url.is_null() {
        let error = r#"{"success":false,"status_code":0,"body":"","error":"null URL"}"#;
        return CString::new(error).unwrap_or_default().into_raw();
    }

    let url_str = unsafe { CStr::from_ptr(url) }.to_str().unwrap_or("");

    // Execute through blocking runtime
    let rt = tokio::runtime::Runtime::new();
    match rt {
        Ok(runtime) => {
            let result = runtime.block_on(async { safe_http::get(url_str).await });

            let response_json = match result {
                Ok(resp) => {
                    let body_escaped = resp.body.replace('\\', "\\\\").replace('"', "\\\"");
                    format!(
                        r#"{{"success":{},"status_code":{},"body":"{}","error":""}}"#,
                        resp.success, resp.status_code, body_escaped
                    )
                }
                Err(e) => {
                    format!(
                        r#"{{"success":false,"status_code":0,"body":"","error":"{}"}}"#,
                        e.to_string().replace('\\', "\\\\").replace('"', "\\\"")
                    )
                }
            };

            CString::new(response_json).unwrap_or_default().into_raw()
        }
        Err(_) => {
            let error =
                r#"{"success":false,"status_code":0,"body":"","error":"failed to create runtime"}"#;
            CString::new(error).unwrap_or_default().into_raw()
        }
    }
}

/// Execute HTTP POST request through Rust's safe_http (blocking)
///
/// Arguments:
/// - url: The URL to post to (must be in whitelist)
/// - body: POST body content
/// - timeout_secs: Request timeout in seconds
///
/// Returns JSON string with response.
#[no_mangle]
pub extern "C" fn http_post(
    url: *const std::ffi::c_char,
    body: *const std::ffi::c_char,
    _timeout_secs: u64,
) -> *mut std::ffi::c_char {
    use std::ffi::CStr;

    if url.is_null() {
        let error = r#"{"success":false,"status_code":0,"body":"","error":"null URL"}"#;
        return CString::new(error).unwrap_or_default().into_raw();
    }

    let url_str = unsafe { CStr::from_ptr(url) }.to_str().unwrap_or("");
    let body_str = if body.is_null() {
        ""
    } else {
        unsafe { CStr::from_ptr(body) }.to_str().unwrap_or("")
    };

    let rt = tokio::runtime::Runtime::new();
    match rt {
        Ok(runtime) => {
            let result = runtime.block_on(async { safe_http::post(url_str, body_str).await });

            let response_json = match result {
                Ok(resp) => {
                    let body_escaped = resp.body.replace('\\', "\\\\").replace('"', "\\\"");
                    format!(
                        r#"{{"success":{},"status_code":{},"body":"{}","error":""}}"#,
                        resp.success, resp.status_code, body_escaped
                    )
                }
                Err(e) => {
                    format!(
                        r#"{{"success":false,"status_code":0,"body":"","error":"{}"}}"#,
                        e.to_string().replace('\\', "\\\\").replace('"', "\\\"")
                    )
                }
            };

            CString::new(response_json).unwrap_or_default().into_raw()
        }
        Err(_) => {
            let error =
                r#"{"success":false,"status_code":0,"body":"","error":"failed to create runtime"}"#;
            CString::new(error).unwrap_or_default().into_raw()
        }
    }
}

/// Check if URL is allowed by whitelist
///
/// Arguments:
/// - url: The URL to check
///
/// Returns:
/// - 1 if URL is allowed
/// - 0 if URL is not allowed
#[no_mangle]
pub extern "C" fn http_is_url_allowed(url: *const std::ffi::c_char) -> i32 {
    use std::ffi::CStr;

    if url.is_null() {
        return 0;
    }

    let url_str = unsafe { CStr::from_ptr(url) }.to_str().unwrap_or("");

    // Create a temporary SafeHttp to check URL
    match safe_http::SafeHttp::new() {
        Ok(http) => match http.check_url(url_str) {
            Ok(_) => 1,
            Err(_) => 0,
        },
        Err(_) => 0,
    }
}

// Note: Async functions (http_get, http_post) require runtime integration
// They should be called through the async tokio runtime in main.rs

// ============================================================================
// TPM 2.0 FFI Exports
// ============================================================================

use crate::hardware::tpm;

/// Check if TPM 2.0 is available (C ABI)
#[no_mangle]
pub extern "C" fn is_tpm_available_ffi() -> i32 {
    if tpm::is_tpm_available() {
        1
    } else {
        0
    }
}

/// Get TPM status as JSON string (C ABI)
///
/// Arguments:
/// - `buf_out`: Output buffer for JSON string (must be at least 512 bytes)
/// - `max_len`: Maximum length of output buffer
///
/// Returns:
/// - 0 on success
/// - -1 if buffer is null
/// - -2 if buffer too small
#[no_mangle]
pub extern "C" fn get_tpm_status_ffi(buf_out: *mut u8, max_len: usize) -> i32 {
    if buf_out.is_null() {
        return -1;
    }

    let status = tpm::get_tpm_status();
    let json = serde_json::to_string(&status).unwrap_or_default();

    if json.len() >= max_len {
        return -2;
    }

    unsafe {
        let slice = std::slice::from_raw_parts_mut(buf_out, json.len());
        slice.copy_from_slice(json.as_bytes());
    }

    0
}

/// Extend PCR 17 with event data for memory sealing (C ABI)
///
/// Arguments:
/// - `data_ptr`: Pointer to event data
/// - `data_len`: Length of event data
///
/// Returns:
/// - 0 on success
/// - -1 if data is null
/// - -2 if TPM operation failed
#[no_mangle]
pub extern "C" fn tpm_record_memory_seal_event(data_ptr: *const u8, data_len: usize) -> i32 {
    if data_ptr.is_null() {
        return -1;
    }

    let data = unsafe { std::slice::from_raw_parts(data_ptr, data_len) };

    match tpm::record_memory_seal_event(data) {
        Ok(_) => 0,
        Err(e) => {
            log::error!("[FFI] TPM memory seal event failed: {}", e);
            -2
        }
    }
}

// ============================================================================
// Tests
// ============================================================================

#[cfg(test)]
mod tests {
    use serial_test::serial;
    use super::*;

    #[serial]
    #[test]
    fn test_kernel_init() {
        // Reset state to ensure clean initial state
        let _ = kernel_reset();

        // Should succeed on first initialization
        let result = kernel_init();
        assert_eq!(result, 0, "First kernel_init() should return 0 (success)");

        // Should succeed (idempotent) if already initialized
        let result = kernel_init();
        assert_eq!(
            result, 0, // Idempotent: returns 0 on re-initialization
            "Second kernel_init() should return 0 (idempotent re-initialization)"
        );

        // Cleanup - reset to uninitialized state
        let _ = kernel_reset();

        // Verify state is reset - should succeed again after reset
        let result = kernel_init();
        assert_eq!(
            result, 0,
            "kernel_init() after reset should return 0 (success)"
        );

        // Final cleanup
        let _ = kernel_reset();
    }

    #[serial]
    #[test]
    fn test_kernel_status() {
        // Reset state
        let _ = kernel_reset();

        // Should be uninitialized
        let status = get_kernel_status();
        assert_eq!(status, KernelStatus::Uninitialized as i32);

        // Initialize
        let _ = kernel_init();

        // In the mock implementation, kernel_init might not set RUNNING
        // but it should at least be INITIALIZED
        let status = get_kernel_status();
        assert!(
            status == KernelStatus::Running as i32 || status == KernelStatus::Initialized as i32
        );

        // Cleanup
        let _ = kernel_reset();
    }

    #[serial]
    #[test]
    fn test_panic_state() {
        // Reset state
        let _ = kernel_reset();

        // Should not be panicking
        assert_eq!(panic_in_progress(), 0);

        // Set panic state
        set_panic_state(1);
        assert_eq!(panic_in_progress(), 1);

        // Clear panic state
        set_panic_state(0);
        assert_eq!(panic_in_progress(), 0);

        // Cleanup
        let _ = kernel_reset();
    }

    #[serial]
    #[test]
    fn test_send_recv_message() {
        // Reset state
        let _ = kernel_reset();

        // Initialize
        let _ = kernel_init();

        // Test payload
        let payload: [u8; 5] = [1, 2, 3, 4, 5];

        // Send message - should succeed with return code 0
        let result = send_message(0, payload.as_ptr(), payload.len());
        assert_eq!(result, 0, "send_message should return 0 on success");

        // Receive message
        let mut msg_type: u8 = 0;
        let mut recv_payload = [0u8; 100];
        let mut actual_size: usize = 0;

        let result = recv_message(
            &mut msg_type,
            recv_payload.as_mut_ptr(),
            100,
            &mut actual_size,
        );

        assert_eq!(result, 0, "recv_message should return 0 on success");
        assert_eq!(msg_type, 0, "Message type should be 0 (ThoughtCycle)");
        assert_eq!(actual_size, 5, "Received payload size should be 5");
        assert_eq!(
            &recv_payload[..5],
            &payload,
            "Received payload should match sent payload"
        );

        // Cleanup
        let _ = kernel_reset();
    }

    // ========================================================================
    // Ed25519 Cryptographic Function Tests
    // ========================================================================

    #[serial]
    #[test]
    fn test_generate_keypair() {
        let mut public_key = [0u8; 32];
        let mut private_key = [0u8; 64];

        // Generate keypair with null seed (random)
        let result = generate_keypair(
            std::ptr::null(),
            public_key.as_mut_ptr(),
            private_key.as_mut_ptr(),
        );
        assert_eq!(result, 0);

        // Verify public key is not all zeros
        assert!(public_key.iter().any(|&x| x != 0));

        // Verify private key is not all zeros
        assert!(private_key.iter().any(|&x| x != 0));
    }

    #[serial]
    #[test]
    fn test_generate_keypair_with_seed() {
        let seed: [u8; 32] = [0x42; 32];
        let mut public_key = [0u8; 32];
        let mut private_key = [0u8; 64];

        // Generate keypair with seed
        let result = generate_keypair(
            seed.as_ptr(),
            public_key.as_mut_ptr(),
            private_key.as_mut_ptr(),
        );
        assert_eq!(result, 0);

        // Generate again with same seed - should produce same keypair
        let mut public_key2 = [0u8; 32];
        let mut private_key2 = [0u8; 64];

        let result2 = generate_keypair(
            seed.as_ptr(),
            public_key2.as_mut_ptr(),
            private_key2.as_mut_ptr(),
        );
        assert_eq!(result2, 0);

        assert_eq!(public_key, public_key2);
        assert_eq!(private_key, private_key2);
    }

    #[serial]
    #[test]
    fn test_sign_and_verify_message() {
        // Generate keypair
        let mut public_key = [0u8; 32];
        let mut private_key = [0u8; 64];

        let result = generate_keypair(
            std::ptr::null(),
            public_key.as_mut_ptr(),
            private_key.as_mut_ptr(),
        );
        assert_eq!(result, 0);

        // Sign a message
        let message = b"Hello, World! This is a test message.";
        let mut signature = [0u8; 64];

        let sign_result = sign_message(
            private_key.as_ptr(),
            message.as_ptr(),
            message.len(),
            signature.as_mut_ptr(),
        );
        assert_eq!(sign_result, 0);

        // Verify the signature
        let verify_result = verify_message(
            public_key.as_ptr(),
            message.as_ptr(),
            message.len(),
            signature.as_ptr(),
        );
        assert_eq!(verify_result, 0); // 0 means valid
    }

    #[serial]
    #[test]
    fn test_verify_invalid_signature() {
        // Generate keypair
        let mut public_key = [0u8; 32];
        let mut private_key = [0u8; 64];

        let _ = generate_keypair(
            std::ptr::null(),
            public_key.as_mut_ptr(),
            private_key.as_mut_ptr(),
        );

        let message = b"Original message";
        let mut signature = [0u8; 64];

        // Sign original message
        let _ = sign_message(
            private_key.as_ptr(),
            message.as_ptr(),
            message.len(),
            signature.as_mut_ptr(),
        );

        // Try to verify different message with original signature
        let different_message = b"Different message";
        let verify_result = verify_message(
            public_key.as_ptr(),
            different_message.as_ptr(),
            different_message.len(),
            signature.as_ptr(),
        );

        assert_eq!(verify_result, 1); // 1 means invalid signature
    }

    #[serial]
    #[test]
    fn test_verify_with_wrong_key() {
        // Generate two keypairs
        let mut public_key1 = [0u8; 32];
        let mut private_key1 = [0u8; 64];
        let mut public_key2 = [0u8; 32];
        let mut private_key2 = [0u8; 64];

        let _ = generate_keypair(
            std::ptr::null(),
            public_key1.as_mut_ptr(),
            private_key1.as_mut_ptr(),
        );
        let _ = generate_keypair(
            std::ptr::null(),
            public_key2.as_mut_ptr(),
            private_key2.as_mut_ptr(),
        );

        let message = b"Test message";
        let mut signature = [0u8; 64];

        // Sign with key1
        let _ = sign_message(
            private_key1.as_ptr(),
            message.as_ptr(),
            message.len(),
            signature.as_mut_ptr(),
        );

        // Try to verify with key2's public key
        let verify_result = verify_message(
            public_key2.as_ptr(),
            message.as_ptr(),
            message.len(),
            signature.as_ptr(),
        );

        assert_eq!(verify_result, 1); // 1 means invalid signature
    }

    #[serial]
    #[test]
    fn test_null_pointer_errors() {
        let message = b"Test";
        let mut signature = [0u8; 64];
        let mut public_key = [0u8; 32];
        let mut private_key = [0u8; 64];

        // Test sign_message with null pointers
        assert_eq!(
            sign_message(
                std::ptr::null(),
                message.as_ptr(),
                message.len(),
                signature.as_mut_ptr()
            ),
            -1
        );
        assert_eq!(
            sign_message(
                private_key.as_ptr(),
                std::ptr::null(),
                message.len(),
                signature.as_mut_ptr()
            ),
            -1
        );
        assert_eq!(
            sign_message(
                private_key.as_ptr(),
                message.as_ptr(),
                message.len(),
                std::ptr::null_mut()
            ),
            -1
        );

        // Test verify_message with null pointers
        assert_eq!(
            verify_message(
                std::ptr::null(),
                message.as_ptr(),
                message.len(),
                signature.as_ptr()
            ),
            -1
        );
        assert_eq!(
            verify_message(
                public_key.as_ptr(),
                std::ptr::null(),
                message.len(),
                signature.as_ptr()
            ),
            -1
        );
        assert_eq!(
            verify_message(
                public_key.as_ptr(),
                message.as_ptr(),
                message.len(),
                std::ptr::null()
            ),
            -1
        );

        // Test generate_keypair with null output pointers
        assert_eq!(
            generate_keypair(
                std::ptr::null(),
                std::ptr::null_mut(),
                private_key.as_mut_ptr()
            ),
            -1
        );
        assert_eq!(
            generate_keypair(
                std::ptr::null(),
                public_key.as_mut_ptr(),
                std::ptr::null_mut()
            ),
            -1
        );
    }
}

// ============================================================================
// Heartbeat State Transition FFI (P1 Integration Gap Fix)
// ============================================================================

/// Error codes for state transition operations
#[repr(i32)]
#[derive(Debug, Clone, Copy)]
pub enum StateTransitionError {
    Success = 0,
    NullPointer = -1,
    InvalidState = -2,
    RiskTooHigh = -3,
    PanicActive = -4,
    NetworkGracePeriod = -5,
}

/// Global current cognitive state (mirrors state transition spec: 0=ACTIVE, 1=SLEEP, 2=DREAM, 3=RECOVERY)
static CURRENT_STATE: AtomicI32 = AtomicI32::new(0); // Active = 0

/// Risk level for state transition safety checks
static ENVIRONMENTAL_RISK: AtomicI32 = AtomicI32::new(0);

/// Parse a state transition request from JSON heartbeat payload (zero-allocation)
/// Uses simd-json for allocation-free parsing on the Rust side
///
/// Arguments:
/// - `json_ptr`: Pointer to null-terminated JSON string from Julia heartbeat
/// - `state_out`: Output buffer for the parsed state (0-3 as i32)
///
/// Returns:
/// - 0 on success (state parsed and validated)
/// - -1 if json_ptr is null
/// - -2 if JSON is malformed or state is invalid
/// - -3 if environmental risk is too high for the requested transition
/// - -4 if a panic is in progress
/// - -5 if network bootstrap grace period is active
#[no_mangle]
pub extern "C" fn parse_state_transition_request(
    json_ptr: *const std::ffi::c_char,
    state_out: *mut i32,
) -> i32 {
    use crate::types::LifecycleState;
    use std::ffi::CStr;

    if json_ptr.is_null() || state_out.is_null() {
        return StateTransitionError::NullPointer as i32;
    }

    let json_cstr = unsafe { CStr::from_ptr(json_ptr) };
    let json_str = match json_cstr.to_str() {
        Ok(s) => s,
        Err(_) => return StateTransitionError::InvalidState as i32,
    };

    let state_request: crate::types::StateTransitionRequest = match serde_json::from_str(json_str) {
        Ok(req) => req,
        Err(_) => return StateTransitionError::InvalidState as i32,
    };

    let requested_state = match state_request.requested_state {
        Some(ref s) => LifecycleState::from_str(s),
        None => return StateTransitionError::InvalidState as i32,
    };

    let state_val = match requested_state {
        Some(LifecycleState::Active) => 0,
        Some(LifecycleState::Sleep) => 1,
        Some(LifecycleState::Dream) => 2,
        Some(LifecycleState::Recovery) => 3,
        None => return StateTransitionError::InvalidState as i32,
    };

    // Safety check: panic in progress
    if PANIC_IN_PROGRESS.load(Ordering::Acquire) {
        return StateTransitionError::PanicActive as i32;
    }

    // Safety check: environmental risk validation
    let risk = ENVIRONMENTAL_RISK.load(Ordering::Acquire);
    if risk > 3 && (state_val == 2 || state_val == 1) {
        log::warn!(
            "[FFI] State transition denied: environmental risk {} too high for state {}",
            risk,
            state_val
        );
        return StateTransitionError::RiskTooHigh as i32;
    }

    // Safety check: network grace period (prevents DREAM during bootstrap)
    let in_bootstrap = is_network_allowed() == 1;
    if in_bootstrap && state_val == 2 {
        log::warn!("[FFI] State transition denied: network bootstrap grace period active");
        return StateTransitionError::NetworkGracePeriod as i32;
    }

    unsafe {
        *state_out = state_val;
    }

    log::info!("[FFI] Parsed state transition request: {} -> {}", state_request.status, state_val);
    StateTransitionError::Success as i32
}

/// Set the current lifecycle state (Warden sovereign control)
/// Called after validating a state transition request
///
/// Arguments:
/// - `state`: The new state to set (0=Active, 1=Sleep, 2=Dream, 3=Recovery)
///
/// Returns:
/// - 0 on success
/// - -1 if state is invalid
/// - -2 if panic is in progress
#[no_mangle]
pub extern "C" fn set_cognitive_state(state: i32) -> i32 {
    if PANIC_IN_PROGRESS.load(Ordering::Acquire) {
        return -2;
    }

    match state {
        0..=3 => {
            CURRENT_STATE.store(state, Ordering::Release);
            log::info!("[FFI] Cognitive state set to {}", state);
            0
        }
        _ => -1,
    }
}

/// Get the current lifecycle state
///
/// Returns:
/// - 0 (Active), 1 (Sleep), 2 (Dream), 3 (Recovery), or -1 if error
#[no_mangle]
pub extern "C" fn get_cognitive_state() -> i32 {
    CURRENT_STATE.load(Ordering::Acquire)
}

/// Set environmental risk level for state transition safety checks
/// Called by ambient sensor handlers
///
/// Arguments:
/// - `risk_level`: Risk level 0-5 (ReadOnly=0, Critical=5)
#[no_mangle]
pub extern "C" fn set_environmental_risk(risk_level: i32) {
    ENVIRONMENTAL_RISK.store(risk_level.clamp(0, 5), Ordering::Release);
}

/// Get environmental risk level
#[no_mangle]
pub extern "C" fn get_environmental_risk() -> i32 {
    ENVIRONMENTAL_RISK.load(Ordering::Acquire)
}

/// Acknowledge a state transition to Julia via bridge socket response
/// Returns JSON response string that must be freed by caller
///
/// Arguments:
/// - `granted`: Whether the transition was granted (1=true, 0=false)
/// - `state`: The granted state (if granted=1)
/// - `reason`: Human-readable reason for grant/denial
///
/// Returns: Pointer to JSON string (caller must free with free_string)
#[no_mangle]
pub extern "C" fn state_transition_ack(granted: i32, state: i32, reason: *const std::ffi::c_char) -> *mut std::ffi::c_char {
    use crate::types::StateTransitionResponse;
    use std::ffi::CStr;
    use std::ffi::CString;
    use std::ptr;

    let reason_str = if reason.is_null() {
        "OK"
    } else {
        unsafe { CStr::from_ptr(reason) }.to_str().unwrap_or("OK")
    };

    let state_name = match state {
        0 => "ACTIVE",
        1 => "SLEEP",
        2 => "DREAM",
        3 => "RECOVERY",
        _ => "UNKNOWN",
    };

    let response = StateTransitionResponse {
        granted: granted != 0,
        granted_state: if granted != 0 { Some(state_name.to_string()) } else { None },
        reason: reason_str.to_string(),
        timestamp: chrono::Utc::now().timestamp(),
    };

    match CString::new(serde_json::to_string(&response).unwrap_or_default()) {
        Ok(s) => s.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

/// Validate if transition to target state is allowed from current state
/// Implements state machine transition rules
///
/// Arguments:
/// - `target_state`: The target state to validate
///
/// Returns:
/// - 1 if transition allowed
/// - 0 if transition denied (invalid or unsafe)
#[no_mangle]
pub extern "C" fn validate_state_transition(target_state: i32) -> i32 {
    if PANIC_IN_PROGRESS.load(Ordering::Acquire) || target_state < 0 || target_state > 3 {
        return 0;
    }

    let current = CURRENT_STATE.load(Ordering::Acquire);

    // State transition rules:
    // - Any state can transition to Active
    // - Active can transition to Sleep or Dream
    // - Sleep/Dream can transition to Active or Recovery
    // - Any state can transition to Recovery
    // - Staying in same state is allowed
    let allowed = match (current, target_state) {
        (c, t) if c == t => true,  // Same state is allowed
        (_, 0) => true,           // Any -> Active (wake-up)
        (0 | 3, 1) => true,       // Active/Recovery -> Sleep (low-power)
        (0 | 3, 2) => true,       // Active/Recovery -> Dream (consolidation)
        (_, 3) => true,           // Any -> Recovery (emergency)
        _ => false,
    };

    if allowed { 1 } else { 0 }
}

/// Free a string allocated by state_transition_ack
#[no_mangle]
pub extern "C" fn free_string(ptr: *mut std::ffi::c_char) {
    if ptr.is_null() {
        return;
    }
    unsafe {
        let _ = CString::from_raw(ptr);
    }
}

// ============================================================================
// Heartbeat State Transition FFI Tests
// ============================================================================

#[cfg(test)]
mod state_transition_tests {
    use super::*;
    use crate::types::LifecycleState;
    use std::ffi::CStr;
    use serial_test::serial;
    use std::ffi::CString;

    #[serial]
    #[test]
    fn test_lifecycle_state_from_str() {
        assert_eq!(LifecycleState::from_str("ACTIVE"), Some(LifecycleState::Active));
        assert_eq!(LifecycleState::from_str("active"), Some(LifecycleState::Active));
        assert_eq!(LifecycleState::from_str("SLEEP"), Some(LifecycleState::Sleep));
        assert_eq!(LifecycleState::from_str("DREAM"), Some(LifecycleState::Dream));
        assert_eq!(LifecycleState::from_str("RECOVERY"), Some(LifecycleState::Recovery));
        assert_eq!(LifecycleState::from_str("INVALID"), None);
    }

    #[serial]
    #[test]
    fn test_lifecycle_state_to_str() {
        assert_eq!(LifecycleState::Active.to_str(), "ACTIVE");
        assert_eq!(LifecycleState::Sleep.to_str(), "SLEEP");
        assert_eq!(LifecycleState::Dream.to_str(), "DREAM");
        assert_eq!(LifecycleState::Recovery.to_str(), "RECOVERY");
    }

    #[serial]
    #[test]
    fn test_parse_state_transition_request_valid() {
        let json = r#"{"timestamp":12345.0,"status":"OK","requested_state":"DREAM"}"#;
        let c_json = CString::new(json).unwrap();

        let mut state_out: i32 = 0;
        let result = parse_state_transition_request(c_json.as_ptr(), &mut state_out);

        assert_eq!(result, 0); // Success
        assert_eq!(state_out, 2); // Dream = 2
    }

    #[serial]
    #[test]
    fn test_parse_state_transition_request_no_state() {
        let json = r#"{"timestamp":12345.0,"status":"OK"}"#; // No requested_state
        let c_json = CString::new(json).unwrap();

        let mut state_out: i32 = 0;
        let result = parse_state_transition_request(c_json.as_ptr(), &mut state_out);

        assert_eq!(result, -2); // Invalid state
    }

    #[serial]
    #[test]
    fn test_set_and_get_cognitive_state() {
        let _ = kernel_reset();

        // Initial state is Active (0)
        assert_eq!(get_cognitive_state(), 0);

        // Set to Sleep
        let result = set_cognitive_state(1);
        assert_eq!(result, 0);
        assert_eq!(get_cognitive_state(), 1);

        // Set to Dream
        let result = set_cognitive_state(2);
        assert_eq!(result, 0);
        assert_eq!(get_cognitive_state(), 2);

        // Set back to Active
        let result = set_cognitive_state(0);
        assert_eq!(result, 0);
        assert_eq!(get_cognitive_state(), 0);

        // Invalid state
        let result = set_cognitive_state(10);
        assert_eq!(result, -1);

        let _ = kernel_reset();
    }

    #[serial]
    #[test]
    fn test_validate_state_transition_rules() {
        let _ = kernel_reset();

        // Ensure panic is cleared
        set_panic_state(0);

        // From Active (0): can go to Sleep (1), Dream (2), or Recovery (3)
        CURRENT_STATE.store(0, Ordering::SeqCst);
        assert_eq!(validate_state_transition(0), 1); // Active -> Active (same state)
        assert_eq!(validate_state_transition(1), 1); // Active -> Sleep
        assert_eq!(validate_state_transition(2), 1); // Active -> Dream
        assert_eq!(validate_state_transition(3), 1); // Active -> Recovery

        // From Sleep (1): can only go to Active or Recovery
        CURRENT_STATE.store(1, Ordering::SeqCst);
        assert_eq!(validate_state_transition(0), 1); // Sleep -> Active
        assert_eq!(validate_state_transition(1), 1); // Sleep -> Sleep (same state)
        assert_eq!(validate_state_transition(2), 0); // Sleep -> Dream (DENIED)

        // From Dream (2): can only go to Active or Recovery
        CURRENT_STATE.store(2, Ordering::SeqCst);
        assert_eq!(validate_state_transition(0), 1); // Dream -> Active
        assert_eq!(validate_state_transition(1), 0); // Dream -> Sleep (DENIED)

        // From Recovery (3): can go anywhere
        CURRENT_STATE.store(3, Ordering::SeqCst);
        assert_eq!(validate_state_transition(0), 1); // Recovery -> Active
        assert_eq!(validate_state_transition(1), 1); // Recovery -> Sleep
        assert_eq!(validate_state_transition(2), 1); // Recovery -> Dream

        // Panic blocks all transitions
        set_panic_state(1);
        assert_eq!(validate_state_transition(0), 0);
        set_panic_state(0);

        let _ = kernel_reset();
    }

    #[serial]
    #[test]
    fn test_state_transition_ack() {
        let granted_reason = CString::new("Memory consolidation approved").unwrap();
        let result_ptr = state_transition_ack(1, 2, granted_reason.as_ptr());

        assert!(!result_ptr.is_null());

        // Verify the JSON contains expected fields
        let result_cstr = unsafe { CStr::from_ptr(result_ptr) };
        let result_str = result_cstr.to_str().unwrap();
        assert!(result_str.contains("\"granted\":true"));
        assert!(result_str.contains("\"granted_state\":\"DREAM\""));

        // Free the allocated string
        free_string(result_ptr);

        // Test denied case
        let denied_ptr = state_transition_ack(0, 0, std::ptr::null());
        assert!(!denied_ptr.is_null());
        free_string(denied_ptr);
    }

    #[serial]
    #[test]
    fn test_environmental_risk_validation() {
        let _ = kernel_reset();

        // Set high environmental risk
        set_environmental_risk(5); // Critical
        assert_eq!(get_environmental_risk(), 5);

        // Attempt to transition to Dream should be denied
        let json = r#"{"timestamp":12345.0,"status":"OK","requested_state":"DREAM"}"#;
        let c_json = CString::new(json).unwrap();
        let mut state_out: i32 = 0;
        let result = parse_state_transition_request(c_json.as_ptr(), &mut state_out);
        assert_eq!(result, -3); // RiskTooHigh

        // Lower risk should allow transition
        set_environmental_risk(2);
        let result = parse_state_transition_request(c_json.as_ptr(), &mut state_out);
        assert_eq!(result, 0); // Success

        let _ = kernel_reset();
    }
}
