# cognition/Types/CanonicalTypes.jl - Unified Type System for Neuro-Symbolic Bridge
# Single source of truth for IPC memory layouts and JSON-serializable types
#
# CRITICAL: This module defines canonical types that MUST match the Rust kernel's
# #[repr(C, aligned(8))] structs to prevent segmentation faults.

module CanonicalTypes

using StructTypes
using JSON3

export CognitiveState, TaskRequest, MemoryFragment, GoalJournalEntry
export IPCEntry, ShmRingBufferHeader

# =====================================================================
# 1. COGNITIVE STATES (Control Flow)
# =====================================================================
"""
Defines the current operational state of the ITHERIS daemon.
Backed by UInt8 to ensure fast C-ABI matching with Rust Enums.
"""
@enum CognitiveState::UInt8 begin
    STATE_IDLE      = 0x00
    STATE_REASONING = 0x01
    STATE_RECON     = 0x02
    STATE_VETOED    = 0x03
    STATE_HALTED    = 0x04
end

# =====================================================================
# 2. REST & NEURAL INFERENCE TYPES (Dynamic Allocation)
# =====================================================================
"""
The structure representing an incoming task from the Rust Router.
"""
Base.@kwdef struct TaskRequest
    task_id::String
    objective::String
    security_context::String = "default"
    priority::Int = 1
end
StructTypes.StructType(::Type{TaskRequest}) = StructTypes.Struct()

"""
Data structure for local LLM (Ollama) inference history.
"""
Base.@kwdef struct MemoryFragment
    role::String       # "system", "user", "assistant"
    content::String
    timestamp::Float64
end
StructTypes.StructType(::Type{MemoryFragment}) = StructTypes.Struct()

"""
Fixes the 'GoalJournal not available' persistence warning.
"""
Base.@kwdef struct GoalJournalEntry
    goal_id::String
    description::String
    status::String
    created_at::Float64
end
StructTypes.StructType(::Type{GoalJournalEntry}) = StructTypes.Struct()

# =====================================================================
# 3. INTER-PROCESS COMMUNICATION (Strict Memory Layouts)
# =====================================================================
# WARNING: These structs must maintain exact byte alignment with the 
# Rust #[repr(C, aligned(8))] declarations to prevent segmentation faults.

"""
IPCEntry - Ring buffer entry format matching Rust kernel exactly.
This struct MUST match Rust's #[repr(C, aligned(8))] IPCEntry.
Total size: 4240 bytes

Layout (matching Rust shared_memory.rs:198-209, offsets verified):
- magic: u32           offset 0x00, 4 bytes  ("ITHR" = 0x49544852)
- version: u16         offset 0x04, 2 bytes  (protocol version 0x0001)
- entry_type: u8       offset 0x06, 1 byte  (entry type enum)
- flags: u8          offset 0x07, 1 byte  (status flags)
- length: u32          offset 0x08, 4 bytes  (payload length)
- identity: [u8; 32]   offset 0x0C, 32 bytes (cryptographic identity)
- message_hash: [u8; 32] offset 0x2C, 32 bytes (SHA-256 hash)
- signature: [u8; 64]    offset 0x4C, 64 bytes (Ed25519/HMAC signature)
- payload: [u8; 4096]  offset 0x94, 4096 bytes (variable length payload)
- checksum: u32          offset 0x1094, 4 bytes (CRC32)
"""
struct IPCEntry
    magic::UInt32               # 0x00 - "ITHR" (0x49544852)
    version::UInt16             # 0x04 - Protocol version (0x0001)
    entry_type::UInt8           # 0x06 - Entry type
    flags::UInt8                # 0x07 - Flags
    length::UInt32              # 0x08 - Payload length
    identity::NTuple{32, UInt8}     # 0x0C - Cryptographic identity
    message_hash::NTuple{32, UInt8}  # 0x2C - SHA-256 hash of payload
    signature::NTuple{64, UInt8}    # 0x4C - Ed25519/HMAC signature
    payload::NTuple{4096, UInt8}   # 0x94 - Variable length payload
    checksum::UInt32            # 0x1094 - CRC32
end

"""
ShmRingBufferHeader - Ring buffer metadata header matching Rust kernel.
This struct MUST match Rust's #[repr(C, aligned(8))] ShmRingBufferHeader.
Total size: 1048 bytes

Layout mirrors Rust's shared_memory.rs:246-253.
Note: For FFI compatibility, we use UInt64 for head/tail to match
the AtomicUsize field sizes in the Rust version (8 bytes on 64-bit).
"""
struct ShmRingBufferHeader
    magic::UInt32                               # Offset 0x00 - "ITHR" (0x49544852)
    version::UInt16                             # Offset 0x04 - Protocol version (0x0001)
    padding::UInt16                             # Offset 0x06 - Alignment padding
    head::UInt64                                # Offset 0x08 - Producer cursor
    tail::UInt64                                # Offset 0x10 - Consumer cursor
    occupied::NTuple{1024, UInt8}               # Offset 0x18 - Per-slot claim flags
end

# Compile-time size verification
function _verify_and_load_sizes()
    expected_ipc = 4240
    actual_ipc = sizeof(IPCEntry)
    if actual_ipc != expected_ipc
        error("IPCEntry size mismatch! Expected $expected_ipc bytes (Rust), got $actual_ipc bytes")
    end
    
    expected_hdr = 1048
    actual_hdr = sizeof(ShmRingBufferHeader)
    if actual_hdr != expected_hdr
        error("ShmRingBufferHeader size mismatch! Expected $expected_hdr bytes (Rust), got $actual_hdr bytes")
    end
    
    println("[CanonicalTypes] IPC struct sizes verified: IPCEntry=$actual_ipc, ShmRingBufferHeader=$actual_hdr")
    actual_ipc
end

const _SIZE_CHECK = _verify_and_load_sizes()

end # module CanonicalTypes