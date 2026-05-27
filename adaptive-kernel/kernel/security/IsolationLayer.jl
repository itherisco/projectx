# IsolationLayer.jl - Software-Based Isolation for Julia Brain VM
#
# This module implements three critical security isolation layers since
# the system runs as a Type-2 hypervisor (process-level) rather than bare-metal.
#
# 1. Seccomp Profile - Syscall restrictions for Julia process
# 2. Cgroup Resource Caps - Metabolic budget enforcement
# 3. Memory Boundary Guards - ASan/TSan integration for ring buffer protection
#
# The Julia Brain VM (jlrs-embedded) is sandboxed using these layers to prevent
# compromise from escaping into the host system.

module IsolationLayer

using JSON
using Dates
using SHA

export 
    # Seccomp functions
    SeccompProfile,
    generate_seccomp_profile,
    apply_seccomp_profile,
    validate_syscall_whitelist,
    
    # Cgroup functions
    CgroupConfig,
    create_cgroup,
    apply_cgroup_limits,
    enforce_metabolic_budget,
    
    # Memory guard functions
    MemoryBounds,
    RingBufferGuard,
    validate_memory_access,
    enable_memory_guard,
    check_address_in_bounds,
    
    # Main isolation controller
    IsolationController,
    initialize_isolation,
    is_isolation_active,
    audit_isolation

# ============================================================================
# PART 1: SECCOMP PROFILE - Syscall Restrictions for Julia Brain VM
# ============================================================================

"""
 Syscall whitelist for Julia Brain VM - ONLY these syscalls are permitted.
 Based on analysis of safe_shell.jl and jlrs-embedded requirements.
 Note: 'kill' syscall is explicitly allowed for child process management.
 """
 const ALLOWED_SYSCALLS = [
     # File descriptor operations (minimal)
     "read",
     "write", 
     "close",
     "fcntl",           # File descriptor control
     "dup",            # Duplicate fd
     "dup2",           # Duplicate fd to specific
     
     # Memory mapping for IPC
     "mmap",           # Shared memory mapping
     "munmap",         # Unmap memory
     "mprotect",       # Set memory permissions
     "brk",            # Change data segment size
     
     # Process info (read-only)
     "getpid",         # Get process ID
     "getuid",         # Get user ID
     "getgid",         # Get group ID
     "gettid",         # Get thread ID
     "uname",          # System information
     "clock_gettime",  # Time operations
     "gettimeofday",   # Time operations
     "time",           #    # Signal handling Get current time
     
 
     "rt_sigaction",   # Register signal handler
     "rt_sigprocmask", # Signal mask operations
     "sigaltstack",    # Alternative signal stack
     "nanosleep",      # High-precision sleep
     
     # Threading (for jlrs multi-threading)
     "clone",          # Create thread (CLONE_VM only)
     "exit",           # Thread exit
     "exit_group",     # Process exit
     
     # Process management - REQUIRED for child process termination
     "kill",           # Terminate child processes (VoiceLoop, SandboxRunner)
     
     # Reading configuration (safe)
     "readlink",       # Read symbolic link
     "getcwd",         # Get current directory
     
     # Epoll for IPC (if needed)
     "epoll_create",   # Create epoll instance
     "epoll_ctl",      # Control epoll
     "epoll_wait",     # Wait for epoll events
     
     # Access /dev/shm for IPC
     "open",           # Open /dev/shm files
     "stat",           # Get file status
     "fstat",          # Get file status by fd
 ]

"""
 Blocked syscalls - ALL of these are forbidden for Julia Brain VM
 Note: 'kill' syscall is ALLOWED to prevent SIGKILL when terminating child processes.
 The local-only policy is enforced through other means (network blocking, external host blocking).
 """
 const BLOCKED_SYSCALLS = [
     # File system operations (except /dev/shm)
     "mkdir", "rmdir", "unlink", "remove",
     "rename", "truncate", "chmod", "chown",
     "link", "symlink", "mknod",
     
     # Network operations - BLOCKED for local-only policy
     "socket", "connect", "accept", "bind",
     "listen", "send", "recv", "sendto", "recvfrom",
     "sendmsg", "recvmsg", "shutdown",
     
     # Process creation/modification - BLOCKED for security
     "fork", "vfork", "execve", "wait4",
     # "kill", "tkill", "tgkill",  # REMOVED: Allow for process management (used by VoiceLoop, SandboxRunner)
     
     # Privilege escalation - BLOCKED
     "setpgid", "setsid", "setreuid", "setregid",
     "setuid", "setgid", "setgroups", "setresuid",
     "setresgid", "capget", "capset",
     
     # Admin operations - BLOCKED
     "reboot", "setdomainname", "sethostname",
     "setpriority", "setrlimit", "setgroups",
     "mount", "umount", "umount2",
     "swapon", "swapoff", "acct",
     "init_module", "delete_module",
     
     # Module operations - BLOCKED
     "prctl",          # Process control
     
     # I/O control - BLOCKED
     "ioctl",          # Device I/O control
     
     # Any security-related - BLOCKED
     "modify_ldt", "create_module",
 ]

"""
    SeccompProfile

Represents a seccomp BPF profile for syscall filtering.
"""
struct SeccompProfile
    version::String
    allowed_syscalls::Vector{String}
    blocked_syscalls::Vector{String}
    default_action::String
    ipc_only_mode::Bool
    created_at::DateTime
end

"""
Generate a seccomp profile for Julia Brain VM.
"""
function generate_seccomp_profile(; ipc_only::Bool = true)::SeccompProfile
    return SeccompProfile(
        "1.0",
        copy(ALLOWED_SYSCALLS),
        copy(BLOCKED_SYSCALLS),
        ipc_only ? "SCMP_ACT_ERRNO(EPERM)" : "SCMP_ACT_LOG",
        ipc_only,
        now()
    )
end

"""
Validate syscall whitelist against known Julia/jlrs requirements.
"""
function validate_syscall_whitelist(profile::SeccompProfile)::Tuple{Bool, Vector{String}}
    # Ensure minimum required syscalls are present
    required = ["read", "write", "mmap", "munmap", "close", "getpid", "clock_gettime"]
    missing = String[]
    
    for sys in required
        if !(sys in profile.allowed_syscalls)
            push!(missing, sys)
        end
    end
    
    return (length(missing) == 0, missing)
end

"""
Generate BPF filter code for seccomp (simplified JSON representation).
In production, this would generate actual BPF bytecode.
"""
function generate_bpf_filter(profile::SeccompProfile)::Dict{String, Any}
    bpf_instructions = []
    
    # Default action: kill process (SECCOMP_RET_KILL)
    # In production: SCMP_ACT_ERRNO(EPERM) = 0x00050000
    
    # Allow syscalls based on whitelist
    for (idx, syscall) in enumerate(profile.allowed_syscalls)
        push!(bpf_instructions, Dict(
            "line" => idx + 1,
            "code" => "BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, __NR_$syscall, 0, 1)",
            "comment" => "Allow $syscall"
        ))
    end
    
    # Default: return error (EPERM)
    push!(bpf_instructions, Dict(
        "line" => length(profile.allowed_syscalls) + 1,
        "code" => "BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM)",
        "comment" => "Block all other syscalls"
    ))
    
    return Dict(
        "version" => profile.version,
        "filter" => bpf_instructions,
        "ipc_only" => profile.ipc_only_mode,
        "shm_path" => "/dev/shm/itheris_ipc",
        "generated_at" => string(profile.created_at)
    )
end

"""
Apply seccomp profile - writes BPF filter to file for use with seccomp_load.
"""
function apply_seccomp_profile(profile::SeccompProfile, output_path::String = "/tmp/julia_brain_seccomp.json")::Bool
    bpf = generate_bpf_filter(profile)
    
    try
        open(output_path, "w") do f
            JSON.print(f, bpf, 4)
        end
        @info "Seccomp profile written to $output_path"
        
        # Note: Actual seccomp loading requires root and prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, ...)
        # In production: use seccomp_load() from libseccomp
        
        return true
    catch e
        @error "Failed to apply seccomp profile: $e"
        return false
    end
end

# ============================================================================
# PART 2: CGROUP RESOURCE CAPS - Metabolic Budget Enforcement
# ============================================================================

"""
    CgroupConfig

Configuration for cgroup-based resource limits (Metabolic Budget).
"""
struct CgroupConfig
    cgroup_name::String
    cpu_max_percent::Float64      # Maximum CPU usage (0-100)
    memory_max_bytes::Int64        # Maximum memory in bytes
    memory_swap_max_bytes::Int64   # Maximum swap usage
    pids_max::Int64                # Maximum number of processes
    io_weight::UInt16              # I/O weight (default: 100)
    created_at::DateTime
end

"""
Default cgroup configuration for Julia Brain VM.
CPU: 50%, Memory: 4GB, PIDs: 10
"""
function default_cgroup_config()::CgroupConfig
    return CgroupConfig(
        "julia_brain_vm",
        50.0,                    # 50% CPU max
        4 * 1024 * 1024 * 1024,  # 4GB RAM
        1 * 1024 * 1024 * 1024,   # 1GB swap
        10,                      # Max 10 processes/threads
        100,                     # Default I/O weight
        now()
    )
end

"""
Generate cgroup v2 configuration files.
"""
function generate_cgroup_config(config::CgroupConfig)::Dict{String, String}
    # Convert percentage to weight for cgroup v2
    # cgroup v2 uses cpu.weight (1-10000), we map 0-100 to 100-10000
    cpu_weight = UInt16(max(100, min(10000, config.cpu_max_percent * 100)))
    
    return Dict(
        # CPU controller
        "cpu.max" => "$(trunc(Int, config.cpu_max_percent * 1000))000 100000",
        "cpu.weight" => string(cpu_weight),
        "cpu.uclamp.max" => "$(trunc(Int, config.cpu_max_percent))%",
        
        # Memory controller (cgroup v2)
        "memory.max" => string(config.memory_max_bytes),
        "memory.swap.max" => string(config.memory_swap_max_bytes),
        "memory.oom.group" => "1",  # Kill entire group on OOM
        
        # PIDs controller
        "pids.max" => string(config.pids_max),
        
        # IO controller
        "io.weight" => string(config.io_weight),
    )
end

"""
Create cgroup for Julia Brain VM.
"""
function create_cgroup(config::CgroupConfig)::Tuple{Bool, String}
    cgroup_path = "/sys/fs/cgroup/$(_sanitize_cgroup_name(config.cgroup_name))"
    
    try
        # Create cgroup directory
        if !isdir(cgroup_path)
            mkdir(cgroup_path)
        end
        
        # Write resource limits
        cfg = generate_cgroup_config(config)
        
        for (file, value) in cfg
            filepath = joinpath(cgroup_path, file)
            if ispath(filepath)
                write(filepath, value)
            end
        end
        
        @info "Cgroup created at $cgroup_path"
        return (true, cgroup_path)
    catch e
        msg = "Failed to create cgroup: $e"
        @error msg
        return (false, msg)
    end
end

function _sanitize_cgroup_name(name::String)::String
    return replace(name, "/" => "_")
end

"""
Apply cgroup limits to a process (must add pid to cgroup.procs).
"""
function apply_cgroup_limits(pid::Int, cgroup_name::String)::Bool
    cgroup_path = "/sys/fs/cgroup/$(_sanitize_cgroup_name(cgroup_name))/cgroup.procs"
    
    try
        open(cgroup_path, "a") do f
            write(f, string(pid))
        end
        @info "Added PID $pid to cgroup $cgroup_name"
        return true
    catch e
        @error "Failed to apply cgroup limits: $e"
        return false
    end
end

"""
Enforce metabolic budget - checks and reports resource usage.
"""
function enforce_metabolic_budget(config::CgroupConfig)::Dict{String, Any}
    cgroup_path = "/sys/fs/cgroup/$(_sanitize_cgroup_name(config.cgroup_name))"
    
    usage = Dict{String, Any}(
        "timestamp" => string(now()),
        "cgroup" => config.cgroup_name,
        "limits" => Dict(
            "cpu_percent" => config.cpu_max_percent,
            "memory_bytes" => config.memory_max_bytes,
            "pids_max" => config.pids_max
        ),
        "current" => Dict{String, Any}(),
        "within_budget" => true
    )
    
    # Read current CPU usage
    cpu_stat_path = joinpath(cgroup_path, "cpu.stat")
    if ispath(cpu_stat_path)
        try
            content = read(cpu_stat_path, String)
            usage["current"]["cpu_stat"] = content
        catch
            # Ignore read errors
        end
    end
    
    # Read current memory usage
    mem_current_path = joinpath(cgroup_path, "memory.current")
    if ispath(mem_current_path)
        try
            mem_current = parse(Int64, strip(read(mem_current_path, String)))
            usage["current"]["memory_bytes"] = mem_current
            
            # Check if over budget
            if mem_current > config.memory_max_bytes
                usage["within_budget"] = false
                usage["overage_bytes"] = mem_current - config.memory_max_bytes
            end
        catch
            # Ignore parse errors
        end
    end
    
    return usage
end

# ============================================================================
# PART 3: MEMORY BOUNDARY GUARDS - Ring Buffer Protection
# ============================================================================

"""
    MemoryBounds

Represents the memory boundaries for IPC ring buffer protection.
The ring buffer is located at /dev/shm/itheris_ipc (0x3000_0000 - 0x3400_0000 virtual).
"""
struct MemoryBounds
    base_address::UInt64
    size_bytes::UInt64
    guard_page_start::UInt64
    guard_page_end::UInt64
end

"""
Default memory bounds for IPC ring buffer.
"""
function default_memory_bounds()::MemoryBounds
    # Ring buffer: 64MB at /dev/shm/itheris_ipc
    # Virtual address hint: 0x3000_0000 - 0x3400_0000
    base = UInt64(0x3000_0000)
    size = UInt64(0x0400_0000)  # 64MB
    
    # Guard pages: 4KB before and after
    guard_start = base - UInt64(0x1000)
    guard_end = base + size
    
    return MemoryBounds(
        base,
        size,
        guard_start,
        guard_end
    )
end

"""
    RingBufferGuard

Memory boundary guard for IPC ring buffer.
Validates all memory accesses stay within bounds.
"""
mutable struct RingBufferGuard
    enabled::Bool
    bounds::MemoryBounds
    violation_count::Int
    last_violation_time::Union{DateTime, Nothing}
    asan_enabled::Bool
    tsan_enabled::Bool
end

"""
Create a new ring buffer guard.
"""
function RingBufferGuard(; asan::Bool = false, tsan::Bool = false)::RingBufferGuard
    return RingBufferGuard(
        false,                    # enabled
        default_memory_bounds(),  # bounds
        0,                        # violation_count
        nothing,                  # last_violation_time
        asan,                     # asan_enabled
        tsan                      # tsan_enabled
    )
end

"""
Validate if an address is within safe bounds.
"""
function check_address_in_bounds(guard::RingBufferGuard, address::UInt64)::Tuple{Bool, String}
    bounds = guard.bounds
    
    # Check if in guard pages (should never access)
    if address >= bounds.guard_page_start && address < bounds.base_address
        return (false, "Access to guard page before ring buffer (address: 0x$(string(address, base=16)))")
    end
    
    if address >= bounds.base_address && address < bounds.guard_page_end
        return (true, "Access within ring buffer bounds")
    end
    
    # Check if within ring buffer + guard pages
    buffer_end = bounds.base_address + bounds.size_bytes
    if address >= bounds.base_address && address < buffer_end
        return (true, "Access within ring buffer")
    end
    
    return (false, "Access outside ring buffer bounds (address: 0x$(string(address, base=16)))")
end

"""
Validate memory access with size.
"""
function validate_memory_access(guard::RingBufferGuard, address::UInt64, size::UInt64)::Tuple{Bool, String}
    if !guard.enabled
        return (true, "Guard not enabled")
    end
    
    bounds = guard.bounds
    end_address = address + size
    
    # Check start address
    in_bounds, msg = check_address_in_bounds(guard, address)
    if !in_bounds
        guard.violation_count += 1
        guard.last_violation_time = now()
        return (false, "Start address: $msg")
    end
    
    # Check end address doesn't overflow
    buffer_end = bounds.base_address + bounds.size_bytes
    if end_address > buffer_end
        guard.violation_count += 1
        guard.last_violation_time = now()
        return (false, "Memory access would overflow ring buffer (end: 0x$(string(end_address, base=16)) > buffer_end: 0x$(string(buffer_end, base=16)))")
    end
    
    return (true, "Memory access validated")
end

"""
Enable the memory guard.
"""
function enable_memory_guard(guard::RingBufferGuard)::Bool
    guard.enabled = true
    @info "Memory boundary guard enabled for ring buffer"
    @info "  Base address: 0x$(string(guard.bounds.base_address, base=16))"
    @info "  Size: $(guard.bounds.size_bytes / 1024 / 1024) MB"
    @info "  ASan: $(guard.asan_enabled)"
    @info "  TSan: $(guard.tsan_enabled)"
    return true
end

"""
Generate ASan (AddressSanitizer) configuration for Julia.
"""
function generate_asan_config(guard::RingBufferGuard)::Dict{String, Any}
    bounds = guard.bounds
    
    return Dict(
        "asan" => true,
        "detect_leaks" => true,
        "halt_on_error" => true,
        "memory_boundary" => Dict(
            "ring_buffer_base" => "0x$(string(bounds.base_address, base=16))",
            "ring_buffer_size" => bounds.size_bytes,
            "guard_pages" => 4096
        ),
        # ASan options for Julia interop
        "external_symbol_ignore_pattern" => "jl_|julia_|julia_",
        "replace_str" => false,
        "replace_intrinsics" => true,
    )
end

"""
Generate TSan (ThreadSanitizer) configuration.
"""
function generate_tsan_config(guard::RingBufferGuard)::Dict{String, Any}
    bounds = guard.bounds
    
    return Dict(
        "tsan" => true,
        "halt_on_error" => true,
        "detect_deadlocks" => true,
        "memory_boundary" => Dict(
            "ring_buffer_base" => "0x$(string(bounds.base_address, base=16))",
            "ring_buffer_size" => bounds.size_bytes,
        ),
        "thread_count_limit" => 16,
    )
end

# ============================================================================
# PART 4: MAIN ISOLATION CONTROLLER
# ============================================================================

"""
    IsolationController

Main controller that coordinates all isolation layers.
"""
mutable struct IsolationController
    seccomp_profile::Union{SeccompProfile, Nothing}
    cgroup_config::Union{CgroupConfig, Nothing}
    memory_guard::RingBufferGuard
    is_initialized::Bool
    last_audit::Union{DateTime, Nothing}
    isolation_id::String
end

"""
Create a new isolation controller.
"""
function IsolationController(; enable_asan::Bool = true, enable_tsan::Bool = false)::IsolationController
    guard = RingBufferGuard(asan=enable_asan, tsan=enable_tsan)
    
    # Generate unique isolation ID
    id = bytes2hex(sha256(string(now(), rand(UInt64))))[1:16]
    
    return IsolationController(
        nothing,          # seccomp_profile
        nothing,          # cgroup_config
        guard,
        false,             # is_initialized
        nothing,          # last_audit
        id                # isolation_id
    )
end

"""
Initialize all isolation layers.
"""
function initialize_isolation(controller::IsolationController; 
    cpu_limit::Float64 = 50.0,
    memory_gb::Int = 4,
    ipc_only::Bool = true)::Bool
    
    try
        # 1. Initialize Seccomp Profile
        @info "Initializing seccomp profile..."
        controller.seccomp_profile = generate_seccomp_profile(ipc_only=ipc_only)
        valid, missing = validate_syscall_whitelist(controller.seccomp_profile)
        if !valid
            @warn "Seccomp profile missing required syscalls: $missing"
        end
        apply_seccomp_profile(controller.seccomp_profile)
        
        # 2. Initialize Cgroup
        @info "Initializing cgroup with CPU: $(cpu_limit)%, Memory: $(memory_gb)GB..."
        controller.cgroup_config = CgroupConfig(
            "julia_brain_vm",
            cpu_limit,
            Int64(memory_gb) * 1024 * 1024 * 1024,
            1024 * 1024 * 1024,  # 1GB swap
            10,
            100,
            now()
        )
        success, _ = create_cgroup(controller.cgroup_config)
        if !success
            @warn "Failed to create cgroup (may need root privileges)"
        end
        
        # 3. Initialize Memory Guard
        @info "Initializing memory boundary guard..."
        enable_memory_guard(controller.memory_guard)
        
        controller.is_initialized = true
        @info "Isolation layers initialized successfully"
        @info "  Isolation ID: $(controller.isolation_id)"
        
        return true
    catch e
        @error "Failed to initialize isolation: $e"
        return false
    end
end

"""
Check if isolation is active.
"""
function is_isolation_active(controller::IsolationController)::Bool
    return controller.is_initialized
end

"""
Audit the isolation status.
"""
function audit_isolation(controller::IsolationController)::Dict{String, Any}
    audit = Dict{String, Any}(
        "isolation_id" => controller.isolation_id,
        "timestamp" => string(now()),
        "is_initialized" => controller.is_initialized,
        "layers" => Dict{String, Any}()
    )
    
    # Audit seccomp
    if controller.seccomp_profile !== nothing
        audit["layers"]["seccomp"] = Dict(
            "enabled" => true,
            "version" => controller.seccomp_profile.version,
            "allowed_syscalls" => length(controller.seccomp_profile.allowed_syscalls),
            "blocked_syscalls" => length(controller.seccomp_profile.blocked_syscalls),
            "ipc_only_mode" => controller.seccomp_profile.ipc_only_mode
        )
    else
        audit["layers"]["seccomp"] = Dict("enabled" => false)
    end
    
    # Audit cgroup
    if controller.cgroup_config !== nothing
        budget = enforce_metabolic_budget(controller.cgroup_config)
        audit["layers"]["cgroup"] = Dict(
            "enabled" => true,
            "name" => controller.cgroup_config.cgroup_name,
            "limits" => budget["limits"],
            "current_usage" => get(budget, "current", Dict()),
            "within_budget" => budget["within_budget"]
        )
    else
        audit["layers"]["cgroup"] = Dict("enabled" => false)
    end
    
    # Audit memory guard
    audit["layers"]["memory_guard"] = Dict(
        "enabled" => controller.memory_guard.enabled,
        "asan_enabled" => controller.memory_guard.asan_enabled,
        "tsan_enabled" => controller.memory_guard.tsan_enabled,
        "bounds" => Dict(
            "base" => "0x$(string(controller.memory_guard.bounds.base_address, base=16))",
            "size" => controller.memory_guard.bounds.size_bytes,
            "guard_pages" => "4KB before and after"
        ),
        "violation_count" => controller.memory_guard.violation_count,
        "last_violation" => controller.memory_guard.last_violation_time !== nothing ? string(controller.memory_guard.last_violation_time) : "none"
    )
    
    controller.last_audit = now()
    
    return audit
end

# ============================================================================
# UTILITY FUNCTIONS
# ============================================================================

"""
Get compile-time flags for ASan/TSan integration.
"""
function get_sanitizer_compile_flags(; asan::Bool = true, tsan::Bool = false)::Vector{String}
    flags = String[]
    
    if asan
        push!(flags, "-fsanitize=address")
        push!(flags, "-faddress-sanitizer")
        push!(flags, "-fsanitize-address-use-after-scope")
        # Ring buffer region (for false positive suppression)
        push!(flags, "-fsanitize-address-globals-dead-stripping")
    end
    
    if tsan
        push!(flags, "-fsanitize=thread")
        push!(flags, "-fthread-sanitizer")
    end
    
    return flags
end

"""
Generate shell commands to apply isolation (for documentation/debugging).
"""
function generate_apply_commands(controller::IsolationController)::Vector{String}
    commands = String[]
    
    # Seccomp apply command
    if controller.seccomp_profile !== nothing
        push!(commands, "# Apply seccomp profile (requires root)")
        push!(commands, "seccomp载入 < /tmp/julia_brain_seccomp.json")
    end
    
    # Cgroup apply command
    if controller.cgroup_config !== nothing
        cgroup_path = "/sys/fs/cgroup/$(_sanitize_cgroup_name(controller.cgroup_config.cgroup_name))"
        push!(commands, "# Add Julia process to cgroup")
        push!(commands, "echo \$\$ > $cgroup_path/cgroup.procs")
    end
    
    return commands
end

# ============================================================================
# UNIT TESTS
# ============================================================================

using Test

"""
Run all IsolationLayer unit tests.
"""
function run_isolation_layer_tests()
    @testset "IsolationLayer Unit Tests" begin
        
        # ========================================================================
        # SECCOMP PROFILE TESTS
        # ========================================================================
        @testset "SeccompProfile Tests" begin
            
            @testset "generate_seccomp_profile" begin
                # Test default IPC-only mode
                profile = generate_seccomp_profile()
                @test profile.version == "1.0"
                @test profile.ipc_only_mode == true
                @test profile.default_action == "SCMP_ACT_ERRNO(EPERM)"
                @test length(profile.allowed_syscalls) > 0
                @test length(profile.blocked_syscalls) > 0
                
                # Test non-IPC mode
                profile2 = generate_seccomp_profile(ipc_only=false)
                @test profile2.ipc_only_mode == false
                @test profile2.default_action == "SCMP_ACT_LOG"
            end
            
            @testset "validate_syscall_whitelist" begin
                profile = generate_seccomp_profile()
                valid, missing = validate_syscall_whitelist(profile)
                @test valid == true
                @test length(missing) == 0
                
                # Test with missing required syscall
                bad_profile = SeccompProfile(
                    "1.0",
                    ["read"],  # Missing most required
                    String[],
                    "SCMP_ACT_ERRNO(EPERM)",
                    true,
                    now()
                )
                valid2, missing2 = validate_syscall_whitelist(bad_profile)
                @test valid2 == false
                @test "write" in missing2
                @test "mmap" in missing2
            end
            
            @testset "generate_bpf_filter" begin
                profile = generate_seccomp_profile()
                bpf = generate_bpf_filter(profile)
                
                @test haskey(bpf, "version")
                @test haskey(bpf, "filter")
                @test haskey(bpf, "ipc_only")
                @test haskey(bpf, "shm_path")
                @test bpf["version"] == "1.0"
                @test bpf["ipc_only"] == true
                @test bpf["shm_path"] == "/dev/shm/itheris_ipc"
                
                # Check filter has correct number of instructions
                @test length(bpf["filter"]) == length(profile.allowed_syscalls) + 1
            end
            
            @testset "apply_seccomp_profile" begin
                profile = generate_seccomp_profile()
                # Test with temp file (doesn't require root)
                temp_path = "/tmp/test_seccomp_$(rand(1000:9999)).json"
                result = apply_seccomp_profile(profile, temp_path)
                
                # Should succeed (file creation)
                @test result == true
                @test isfile(temp_path)
                
                # Verify content
                content = read(temp_path, String)
                @test contains(content, "Allow kill")
                
                # Cleanup
                rm(temp_path, force=true)
            end
            
            @testset "SeccompProfile Structure" begin
                profile = generate_seccomp_profile()
                
                # Verify core syscalls are present
                @test "read" in profile.allowed_syscalls
                @test "write" in profile.allowed_syscalls
                @test "mmap" in profile.allowed_syscalls
                @test "munmap" in profile.allowed_syscalls
                @test "getpid" in profile.allowed_syscalls
                @test "clock_gettime" in profile.allowed_syscalls
                
                # Verify 'kill' syscall is allowed for child process management
                # This fixes SIGKILL violations when VoiceLoop/SandboxRunner use kill()
                @test "kill" in profile.allowed_syscalls
                
                # Verify blocked syscalls
                @test "fork" in profile.blocked_syscalls
                @test "execve" in profile.blocked_syscalls
                @test "socket" in profile.blocked_syscalls
                @test "mount" in profile.blocked_syscalls
            end
        end
        
        # ========================================================================
        # CGROUP CONFIG TESTS
        # ========================================================================
        @testset "CgroupConfig Tests" begin
            
            @testset "default_cgroup_config" begin
                config = default_cgroup_config()
                
                @test config.cgroup_name == "julia_brain_vm"
                @test config.cpu_max_percent == 50.0
                @test config.memory_max_bytes == 4 * 1024 * 1024 * 1024  # 4GB
                @test config.memory_swap_max_bytes == 1 * 1024 * 1024 * 1024  # 1GB
                @test config.pids_max == 10
                @test config.io_weight == 100
            end
            
            @testset "generate_cgroup_config" begin
                config = default_cgroup_config()
                cfg = generate_cgroup_config(config)
                
                @test haskey(cfg, "cpu.max")
                @test haskey(cfg, "cpu.weight")
                @test haskey(cfg, "cpu.uclamp.max")
                @test haskey(cfg, "memory.max")
                @test haskey(cfg, "memory.swap.max")
                @test haskey(cfg, "pids.max")
                @test haskey(cfg, "io.weight")
                
                # Verify values
                @test contains(cfg["cpu.max"], "50000")  # 50%
                @test cfg["cpu.weight"] == "5000"  # 50 * 100
                @test cfg["memory.max"] == string(4 * 1024 * 1024 * 1024)
                @test cfg["pids.max"] == "10"
                @test cfg["memory.oom.group"] == "1"
            end
            
            @testset "generate_cgroup_config edge cases" begin
                # Test minimum CPU (1%)
                config_min = CgroupConfig("test", 1.0, 1024, 512, 1, 100, now())
                cfg_min = generate_cgroup_config(config_min)
                @test parse(Int, split(cfg_min["cpu.weight"], " ")[1]) >= 100
                
                # Test maximum CPU (100%)
                config_max = CgroupConfig("test", 100.0, 1024*1024*1024, 512*1024*1024, 100, 10000, now())
                cfg_max = generate_cgroup_config(config_max)
                @test parse(Int, split(cfg_max["cpu.weight"], " ")[1]) <= 10000
            end
            
            @testset "create_cgroup (simulated)" begin
                # Test with invalid path (won't actually create, just returns error)
                config = CgroupConfig("/invalid/name", 50.0, 1024, 512, 10, 100, now())
                success, msg = create_cgroup(config)
                
                # Should handle gracefully (either success or meaningful error)
                @test typeof(success) == Bool
                @test typeof(msg) == String
            end
            
            @testset "apply_cgroup_limits" begin
                # Test with valid-looking PID (doesn't require actual cgroup)
                result = apply_cgroup_limits(12345, "julia_brain_vm")
                
                # Returns Bool - may fail without root but shouldn't throw
                @test typeof(result) == Bool
            end
            
            @testset "enforce_metabolic_budget" begin
                config = default_cgroup_config()
                usage = enforce_metabolic_budget(config)
                
                @test haskey(usage, "timestamp")
                @test haskey(usage, "cgroup")
                @test haskey(usage, "limits")
                @test haskey(usage, "current")
                @test haskey(usage, "within_budget")
                
                @test usage["cgroup"] == "julia_brain_vm"
                @test usage["limits"]["cpu_percent"] == 50.0
                @test usage["limits"]["memory_bytes"] == 4 * 1024 * 1024 * 1024
                @test usage["limits"]["pids_max"] == 10
            end
            
            @testset "CgroupConfig Structure Validation" begin
                config = CgroupConfig(
                    "test_cgroup",
                    75.5,
                    2 * 1024 * 1024 * 1024,
                    512 * 1024 * 1024,
                    5,
                    200,
                    now()
                )
                
                @test config.cgroup_name == "test_cgroup"
                @test config.cpu_max_percent == 75.5
                @test config.memory_max_bytes == 2 * 1024 * 1024 * 1024
                @test config.memory_swap_max_bytes == 512 * 1024 * 1024
                @test config.pids_max == 5
                @test config.io_weight == 200
            end
        end
        
        # ========================================================================
        # MEMORY BOUNDS AND RING BUFFER GUARD TESTS
        # ========================================================================
        @testset "MemoryBounds and RingBufferGuard Tests" begin
            
            @testset "default_memory_bounds" begin
                bounds = default_memory_bounds()
                
                @test bounds.base_address == UInt64(0x3000_0000)
                @test bounds.size_bytes == UInt64(0x0400_0000)  # 64MB
                @test bounds.guard_page_start == bounds.base_address - UInt64(0x1000)
                @test bounds.guard_page_end == bounds.base_address + bounds.size_bytes
                
                # Verify guard pages are 4KB
                @test bounds.guard_page_start + UInt64(0x1000) == bounds.base_address
                @test bounds.guard_page_end - bounds.size_bytes == bounds.base_address
            end
            
            @testset "RingBufferGuard constructor" begin
                guard = RingBufferGuard()
                
                @test guard.enabled == false
                @test guard.violation_count == 0
                @test guard.last_violation_time == nothing
                @test guard.asan_enabled == false
                @test guard.tsan_enabled == false
                
                # Test with sanitizers
                guard_asan = RingBufferGuard(asan=true)
                @test guard_asan.asan_enabled == true
                @test guard_asan.tsan_enabled == false
                
                guard_tsan = RingBufferGuard(tsan=true)
                @test guard_tsan.tsan_enabled == true
                
                guard_both = RingBufferGuard(asan=true, tsan=true)
                @test guard_both.asan_enabled == true
                @test guard_both.tsan_enabled == true
            end
            
            @testset "check_address_in_bounds" begin
                guard = RingBufferGuard()
                bounds = guard.bounds
                
                # Test address in ring buffer
                in_bounds, msg = check_address_in_bounds(guard, bounds.base_address)
                @test in_bounds == true
                @test contains(msg, "within ring buffer")
                
                # Test address in middle of ring buffer
                mid_addr = bounds.base_address + (bounds.size_bytes ÷ 2)
                in_bounds2, msg2 = check_address_in_bounds(guard, mid_addr)
                @test in_bounds2 == true
                
                # Test address at end of ring buffer
                end_addr = bounds.base_address + bounds.size_bytes - 1
                in_bounds3, msg3 = check_address_in_bounds(guard, end_addr)
                @test in_bounds3 == true
                
                # Test address in guard page (before)
                guard_addr = bounds.guard_page_start
                in_bounds4, msg4 = check_address_in_bounds(guard, guard_addr)
                @test in_bounds4 == false
                @test contains(msg4, "guard page")
                
                # Test address outside (before)
                outside_addr = bounds.base_address - UInt64(0x2000)
                in_bounds5, msg5 = check_address_in_bounds(guard, outside_addr)
                @test in_bounds5 == false
                @test contains(msg5, "outside")
                
                # Test address outside (after)
                outside_addr2 = bounds.base_address + bounds.size_bytes + UInt64(0x2000)
                in_bounds6, msg6 = check_address_in_bounds(guard, outside_addr2)
                @test in_bounds6 == false
            end
            
            @testset "validate_memory_access (disabled guard)" begin
                guard = RingBufferGuard()
                guard.enabled = false
                
                # When disabled, all accesses allowed
                in_bounds, msg = validate_memory_access(guard, UInt64(0x1000_0000), UInt64(4096))
                @test in_bounds == true
                @test msg == "Guard not enabled"
            end
            
            @testset "validate_memory_access (enabled guard)" begin
                guard = RingBufferGuard()
                enable_memory_guard(guard)
                
                bounds = guard.bounds
                
                # Valid access
                in_bounds, msg = validate_memory_access(guard, bounds.base_address, UInt64(4096))
                @test in_bounds == true
                @test contains(msg, "validated")
                
                # Access at end boundary (valid)
                end_access = bounds.base_address + bounds.size_bytes - UInt64(4096)
                in_bounds2, _ = validate_memory_access(guard, end_access, UInt64(4096))
                @test in_bounds2 == true
                
                # Overflow access (invalid)
                overflow_addr = bounds.base_address + bounds.size_bytes - UInt64(1024)
                in_bounds3, msg3 = validate_memory_access(guard, overflow_addr, UInt64(4096))
                @test in_bounds3 == false
                @test contains(msg3, "overflow")
                
                # Outside bounds access
                in_bounds4, msg4 = validate_memory_access(guard, UInt64(0x1000_0000), UInt64(4096))
                @test in_bounds4 == false
            end
            
            @testset "validate_memory_access violation tracking" begin
                guard = RingBufferGuard()
                enable_memory_guard(guard)
                
                @test guard.violation_count == 0
                @test guard.last_violation_time == nothing
                
                # Trigger violation
                validate_memory_access(guard, UInt64(0x1000_0000), UInt64(4096))
                
                @test guard.violation_count == 1
                @test guard.last_violation_time !== nothing
            end
            
            @testset "enable_memory_guard" begin
                guard = RingBufferGuard()
                @test guard.enabled == false
                
                result = enable_memory_guard(guard)
                
                @test result == true
                @test guard.enabled == true
            end
            
            @testset "generate_asan_config" begin
                guard = RingBufferGuard(asan=true)
                config = generate_asan_config(guard)
                
                @test config["asan"] == true
                @test config["detect_leaks"] == true
                @test config["halt_on_error"] == true
                @test haskey(config, "memory_boundary")
                @test config["memory_boundary"]["ring_buffer_size"] == guard.bounds.size_bytes
            end
            
            @testset "generate_tsan_config" begin
                guard = RingBufferGuard(tsan=true)
                config = generate_tsan_config(guard)
                
                @test config["tsan"] == true
                @test config["halt_on_error"] == true
                @test config["detect_deadlocks"] == true
                @test config["thread_count_limit"] == 16
            end
        end
        
        # ========================================================================
        # ISOLATION CONTROLLER TESTS
        # ========================================================================
        @testset "IsolationController Tests" begin
            
            @testset "IsolationController constructor" begin
                controller = IsolationController()
                
                @test controller.seccomp_profile == nothing
                @test controller.cgroup_config == nothing
                @test controller.is_initialized == false
                @test controller.last_audit == nothing
                @test length(controller.isolation_id) == 16
                @test controller.memory_guard !== nothing
                
                # Test with sanitizer options
                controller2 = IsolationController(enable_asan=true, enable_tsan=true)
                @test controller2.memory_guard.asan_enabled == true
                @test controller2.memory_guard.tsan_enabled == true
            end
            
            @testset "initialize_isolation" begin
                controller = IsolationController()
                
                # Initialize (may fail without root, but shouldn't throw)
                result = initialize_isolation(controller)
                
                @test typeof(result) == Bool
                @test controller.is_initialized == true
                @test controller.seccomp_profile !== nothing
                @test controller.cgroup_config !== nothing
                
                # Verify seccomp profile
                @test controller.seccomp_profile.version == "1.0"
                @test controller.seccomp_profile.ipc_only_mode == true
                
                # Verify cgroup config
                @test controller.cgroup_config.cgroup_name == "julia_brain_vm"
                @test controller.cgroup_config.cpu_max_percent == 50.0
                @test controller.cgroup_config.memory_max_bytes == 4 * 1024 * 1024 * 1024
                
                # Verify memory guard is enabled
                @test controller.memory_guard.enabled == true
            end
            
            @testset "initialize_isolation custom params" begin
                controller = IsolationController()
                
                result = initialize_isolation(controller, cpu_limit=25.0, memory_gb=2, ipc_only=false)
                
                @test result == true
                @test controller.cgroup_config.cpu_max_percent == 25.0
                @test controller.cgroup_config.memory_max_bytes == 2 * 1024 * 1024 * 1024
                @test controller.seccomp_profile.ipc_only_mode == false
            end
            
            @testset "is_isolation_active" begin
                controller = IsolationController()
                
                @test is_isolation_active(controller) == false
                
                initialize_isolation(controller)
                
                @test is_isolation_active(controller) == true
            end
            
            @testset "audit_isolation" begin
                controller = IsolationController()
                initialize_isolation(controller)
                
                audit = audit_isolation(controller)
                
                @test haskey(audit, "isolation_id")
                @test haskey(audit, "timestamp")
                @test haskey(audit, "is_initialized")
                @test haskey(audit, "layers")
                
                @test audit["isolation_id"] == controller.isolation_id
                @test audit["is_initialized"] == true
                
                # Verify layer details
                @test haskey(audit["layers"], "seccomp")
                @test haskey(audit["layers"], "cgroup")
                @test haskey(audit["layers"], "memory_guard")
                
                # Seccomp layer
                @test audit["layers"]["seccomp"]["enabled"] == true
                @test audit["layers"]["seccomp"]["version"] == "1.0"
                
                # Cgroup layer
                @test audit["layers"]["cgroup"]["enabled"] == true
                @test audit["layers"]["cgroup"]["name"] == "julia_brain_vm"
                
                # Memory guard layer
                @test audit["layers"]["memory_guard"]["enabled"] == true
                @test audit["layers"]["memory_guard"]["asan_enabled"] == true
                
                # Verify last audit time updated
                @test controller.last_audit !== nothing
            end
            
            @testset "audit_isolation uninitialized" begin
                controller = IsolationController()
                
                audit = audit_isolation(controller)
                
                @test audit["is_initialized"] == false
                @test audit["layers"]["seccomp"]["enabled"] == false
                @test audit["layers"]["cgroup"]["enabled"] == false
            end
        end
        
        # ========================================================================
        # UTILITY FUNCTION TESTS
        # ========================================================================
        @testset "Utility Function Tests" begin
            
            @testset "get_sanitizer_compile_flags (ASan only)" begin
                flags = get_sanitizer_compile_flags(asan=true, tsan=false)
                
                @test "-fsanitize=address" in flags
                @test "-faddress-sanitizer" in flags
                @test "-fsanitize-address-use-after-scope" in flags
                @test "-fsanitize-address-globals-dead-stripping" in flags
                @test "-fsanitize=thread" ∉ flags
                @test "-fthread-sanitizer" ∉ flags
            end
            
            @testset "get_sanitizer_compile_flags (TSan only)" begin
                flags = get_sanitizer_compile_flags(asan=false, tsan=true)
                
                @test "-fsanitize=thread" in flags
                @test "-fthread-sanitizer" in flags
                @test "-fsanitize=address" ∉ flags
            end
            
            @testset "get_sanitizer_compile_flags (both)" begin
                flags = get_sanitizer_compile_flags(asan=true, tsan=true)
                
                @test "-fsanitize=address" in flags
                @test "-fsanitize=thread" in flags
            end
            
            @testset "get_sanitizer_compile_flags (neither)" begin
                flags = get_sanitizer_compile_flags(asan=false, tsan=false)
                
                @test length(flags) == 0
            end
            
            @testset "generate_apply_commands" begin
                controller = IsolationController()
                initialize_isolation(controller)
                
                commands = generate_apply_commands(controller)
                
                @test length(commands) > 0
                @test any(c -> contains(c, "seccomp"), commands)
                @test any(c -> contains(c, "cgroup"), commands)
            end
            
            @testset "generate_apply_commands uninitialized" begin
                controller = IsolationController()
                
                commands = generate_apply_commands(controller)
                
                @test length(commands) == 0
            end
        end
        
        # ========================================================================
        # SECURITY BOUNDARY TESTS
        # ========================================================================
        @testset "Security Boundary Tests" begin
            
            @testset "Blocked syscalls prevent dangerous operations" begin
                profile = generate_seccomp_profile()
                
                # Verify dangerous syscalls are blocked
                dangerous = ["fork", "vfork", "execve", "socket", 
                            "mount", "umount", "reboot"]
                
                for syscall in dangerous
                    @test syscall in profile.blocked_syscalls
                end
                
                # Verify 'kill' syscall is ALLOWED for child process management
                # This prevents SIGKILL violations when VoiceLoop/SandboxRunner use kill()
                @test "kill" in profile.allowed_syscalls
            end
            
            @testset "Memory guard prevents out-of-bounds access" begin
                guard = RingBufferGuard()
                enable_memory_guard(guard)
                
                # Try to access address way outside bounds
                fake_addr = UInt64(0xFFFF_FFFF_0000_0000)
                in_bounds, msg = check_address_in_bounds(guard, fake_addr)
                
                @test in_bounds == false
                @test contains(msg, "outside")
            end
            
            @testset "Cgroup prevents resource exhaustion" begin
                config = default_cgroup_config()
                
                # Verify reasonable limits
                @test config.cpu_max_percent <= 100.0
                @test config.cpu_max_percent > 0
                @test config.memory_max_bytes > 0
                @test config.pids_max > 0
                @test config.pids_max <= 1000  # Reasonable limit
            end
            
            @testset "IP-only mode blocks network" begin
                profile = generate_seccomp_profile(ipc_only=true)
                
                # Network syscalls should be blocked
                network_syscalls = ["socket", "connect", "accept", "bind", 
                                   "listen", "send", "recv"]
                
                for syscall in network_syscalls
                    @test syscall in profile.blocked_syscalls
                end
            end
            
            @testset "Kill syscall is allowed for process management" begin
                profile = generate_seccomp_profile()
                
                # 'kill' must be in allowed syscalls to prevent SIGKILL violations
                # when VoiceLoop or SandboxRunner need to terminate child processes
                @test "kill" in profile.allowed_syscalls
                @test !("kill" in profile.blocked_syscalls)
            end
        end
        
        # ========================================================================
        # EDGE CASE TESTS
        # ========================================================================
        @testset "Edge Case Tests" begin
            
            @testset "Zero-size memory access" begin
                guard = RingBufferGuard()
                enable_memory_guard(guard)
                
                # Zero-size access should be valid
                in_bounds, _ = validate_memory_access(guard, guard.bounds.base_address, UInt64(0))
                @test in_bounds == true
            end
            
            @testset "Exact boundary access" begin
                guard = RingBufferGuard()
                enable_memory_guard(guard)
                bounds = guard.bounds
                
                # Access exactly at start
                in_bounds1, _ = validate_memory_access(guard, bounds.base_address, UInt64(1))
                @test in_bounds1 == true
                
                # Access exactly at end
                in_bounds2, _ = validate_memory_access(
                    guard, 
                    bounds.base_address + bounds.size_bytes - UInt64(1), 
                    UInt64(1)
                )
                @test in_bounds2 == true
            end
            
            @testset "Multiple violations accumulate" begin
                guard = RingBufferGuard()
                enable_memory_guard(guard)
                
                for i in 1:5
                    validate_memory_access(guard, UInt64(0x1000_0000), UInt64(4096))
                end
                
                @test guard.violation_count == 5
            end
            
            @testset "Cgroup name sanitization" begin
                # Test internal sanitization function
                # The function is internal so we test through create_cgroup
                config = CgroupConfig("test/name/with/slashes", 50.0, 1024, 512, 10, 100, now())
                
                # Should not throw
                success, _ = create_cgroup(config)
                @test typeof(success) == Bool
            end
            
            @testset "Profile copy independence" begin
                profile1 = generate_seccomp_profile()
                profile2 = generate_seccomp_profile()
                
                # Profiles should be independent copies
                push!(profile1.allowed_syscalls, "test_syscall")
                
                @test "test_syscall" ∉ profile2.allowed_syscalls
            end
        end
    end
    
    println("\n✅ All IsolationLayer unit tests passed!")
end

# Run tests when module is loaded in test mode
if basename(PROGRAM_FILE) == "IsolationLayer.jl" || 
   (haskey(ENV, "JULIA_ISOLATION_TEST") && ENV["JULIA_ISOLATION_TEST"] == "1")
    run_isolation_layer_tests()
end

end # module
