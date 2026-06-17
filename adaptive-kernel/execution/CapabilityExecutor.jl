module CapabilityExecutor
 
using JSON3
using Dates
using SHA
using UUIDs
using HTTP
using Base64
using URI
# SECURITY: Sockets module is imported ONLY for IP address validation (SSRF protection).
# Direct socket connections are NOT permitted - all IPC must go through SocketConnector.
using Sockets: IPAddr, IPv4, IPv6
using Base: IPAddr

struct ExecutionResult
    proposal_id::String
    capability_id::String
    success::Bool
    output::String
    error::Union{String,Nothing}
    executed_at::DateTime
    duration_ms::Float64
end

function _ensure_registry_loaded()
    if !isfile(REGISTRY_PATH)
        return Dict{String,Any}[]
    end
    try
        data = JSON3.read(read(REGISTRY_PATH, String))
        return get(data, :capabilities, get(data, "capabilities", Dict{String,Any}[]))
    catch
        return Dict{String,Any}[]
    end
end

const _CAPABILITY_REGISTRY = _ensure_registry_loaded()
const CAPABILITY_CATALOG = Dict(
    "safe_shell" => Dict("domain" => "shell", "risk" => "high"),
    "safe_http_request" => Dict("domain" => "web", "risk" => "medium"),
    "write_file" => Dict("domain" => "file", "risk" => "medium"),
    "read_file" => Dict("domain" => "file", "risk" => "low"),
    "desktop_launch" => Dict("domain" => "desktop", "risk" => "high"),
    "desktop_focus" => Dict("domain" => "desktop", "risk" => "medium"),
    "observe_cpu" => Dict("domain" => "system", "risk" => "low"),
    "observe_network" => Dict("domain" => "system", "risk" => "low"),
    "observe_filesystem" => Dict("domain" => "system", "risk" => "low"),
    "list_processes" => Dict("domain" => "system", "risk" => "low"),
    "garbage_collect" => Dict("domain" => "system", "risk" => "medium"),
    "optimize_disk" => Dict("domain" => "system", "risk" => "medium"),
    "log_status" => Dict("domain" => "system", "risk" => "low"),
)

function get_capability(id::String)::Dict{String,Any}
    for cap in _CAPABILITY_REGISTRY
        if get(cap, :id, get(cap, "id", "")) == id
            return cap
        end
    end
    return Dict{String,Any}()
end

function verify_token(token::AuthToken, secret::Vector{UInt8})::Bool
    issued_float = datetime2unix(token.issued_at)
    expires_float = datetime2unix(token.expires_at)
    
    payload = vcat(
        Vector{UInt8}(token.proposal_id),
        Vector{UInt8}(token.capability_id),
        reinterpret(UInt8, [issued_float]),
        reinterpret(UInt8, [expires_float])
    )
    
    expected_sig = sha256(vcat(secret, payload))
    if length(token.kernel_signature) != length(expected_sig)
        return false
    end
    if !Base.==(token.kernel_signature, expected_sig)
        return false
    end
    
    if now() > token.expires_at
        return false
    end
    
    return true
end

function _ensure_log_dir()
    log_dir = dirname(AUDIT_LOG_PATH)
    if !isdir(log_dir)
        mkpath(log_dir)
    end
end

function _audit_log(proposal_id, capability_id, success, duration_ms, error_msg="")
    _ensure_log_dir()
    try
        open(AUDIT_LOG_PATH, "a") do f
            timestamp = Dates.format(now(), "yyyy-mm-dd HH:MM:SS")
            status = success ? "SUCCESS" : "FAILED"
            println(f, "$timestamp | $status | $capability_id | $proposal_id | $(round(duration_ms, digits=2))ms | $error_msg")
        end
    catch
    end
end

function _execute_safe_shell(cmd::String, params::Dict{String,Any})::ExecutionResult
    output = ""
    success = false
    error_msg = ""
    
    try
        parts = split(cmd)
        if isempty(parts)
            return ExecutionResult("", "safe_shell", false, "", "Empty command", now(), 0.0)
        end
        allowed = Set(["echo", "date", "hostname", "pwd", "ls", "whoami", "uname"])
        if !(parts[1] in allowed)
            return ExecutionResult("", "safe_shell", false, "", "Command not in capability allowlist", now(), 0.0)
        end
        result = read(Cmd(parts), String)
        output = result
        success = true
    catch e
        error_msg = string(e)
        output = ""
    end
    
    return ExecutionResult(
        "",
        "safe_shell",
        success,
        output,
        isempty(error_msg) ? nothing : error_msg,
        now(),
        0.0
    )
end

function _execute_list_processes(params::Dict{String,Any})::ExecutionResult
    try
        output = read(`ps -eo pid,comm --no-headers`, String)
        return ExecutionResult("", "list_processes", true, output, nothing, now(), 0.0)
    catch e
        return ExecutionResult("", "list_processes", false, "", string(e), now(), 0.0)
    end
end

function _execute_garbage_collect(params::Dict{String,Any})::ExecutionResult
    GC.gc()
    return ExecutionResult("", "garbage_collect", true, "Julia GC cycle completed", nothing, now(), 0.0)
end

function _execute_optimize_disk(params::Dict{String,Any})::ExecutionResult
    target = get(params, "path", get(ENV, "ITHERIS_DATA_DIR", joinpath(homedir(), ".itheris")))
    try
        files = readdir(target)
        return ExecutionResult("", "optimize_disk", true, "Scanned $(length(files)) entries under $target", nothing, now(), 0.0)
    catch e
        return ExecutionResult("", "optimize_disk", false, "", string(e), now(), 0.0)
    end
end

function _execute_log_status(params::Dict{String,Any})::ExecutionResult
    msg = get(params, "message", "status_ok")
    return ExecutionResult("", "log_status", true, "status: $(msg)", nothing, now(), 0.0)
end

function _execute_safe_http(params::Dict{String,Any})::ExecutionResult
    # SECURITY: Block all HTTP requests in offline mode
    if get(ENV, "JULIA_OFFLINE", "false") == "true"
        @warn "[MOCK] HTTP request blocked - offline mode enabled"
        return ExecutionResult("", "safe_http_request", true, "{\"status\": \"offline_mock_active\"}", nothing, now(), 0.0)
    end
    
    url_str = get(params, "url", "")
    success = false
    output = ""
    error_msg = ""
    
    if isempty(url_str)
        return ExecutionResult("", "safe_http_request", false, "", "No URL provided", now(), 0.0)
    end
    
    # URL validation to prevent SSRF attacks
    try
        url = URI(url_str)
        
        # Validate scheme
        if url.scheme ∉ ["http", "https"]
            return ExecutionResult("", "safe_http_request", false, "", 
                                 "URL scheme must be http or https", now(), 0.0)
        end
        
        # Validate host to prevent SSRF
        host = url.host
        if isnothing(host)
            return ExecutionResult("", "safe_http_request", false, "", 
                                 "Invalid URL: missing host", now(), 0.0)
        end
        
        # Block localhost and loopback addresses
        if host in ["localhost", "localhost.localdomain", "127.0.0.1", "::1"]
            return ExecutionResult("", "safe_http_request", false, "", 
                                 "URL cannot point to localhost", now(), 0.0)
        end
        
        # Block private IP ranges (RFC 1918)
        try
            ip = parse(IPAddr, host)
            if (isa(ip, IPv4) && (
               ip.host & 0xFF000000 == 0x00000000 ||        # 0.0.0.0/8
               ip.host & 0xFF000000 == 0x0A000000 ||        # 10.0.0.0/8
               ip.host & 0xFFC00000 == 0x64400000 ||        # 100.64.0.0/10
               ip.host & 0xFFFF0000 == 0xA9FE0000 ||        # 169.254.0.0/16
               ip.host & 0xFFF00000 == 0xAC100000 ||        # 172.16.0.0/12
               ip.host & 0xFFFF0000 == 0xC0A80000 ||        # 192.168.0.0/16
               ip.host & 0xFFFE0000 == 0xC6120000 ||        # 198.18.0.0/15
               ip.host & 0xFFFFFF00 == 0xC6336400 ||        # 198.51.100.0/24
               ip.host & 0xFFFFFF00 == 0xCB007100 ||        # 203.0.113.0/24
               ip.host & 0xF0000000 == 0xE0000000 ||        # 224.0.0.0/4 (Multicast)
               ip.host & 0xF0000000 == 0xF0000000)) ||      # 240.0.0.0/4 (Reserved)
               (isa(ip, IPv6) && (
               ip == IPv6("::1") ||                          # Loopback
               (ip.host & 0xFF000000000000000000000000000000) == 0xFF000000000000000000000000000000 || # Multicast
               (ip.host & 0xFFC00000000000000000000000000000) == 0xFE800000000000000000000000000000 || # Link-local
               (ip.host & 0xFE000000000000000000000000000000) == 0xFC000000000000000000000000000000))  # Unique local
            return ExecutionResult("", "safe_http_request", false, "", 
                                 "URL cannot point to private or reserved IP addresses", now(), 0.0)
        end
        catch
            # If not an IP address, continue with hostname validation
        end
        
        # Additional hostname validation
        if occursin(r"^127\."i, host) || occursin(r"^10\."i, host) || 
           occursin(r"^172\.(1[6-9]|2[0-9]|3[0-1])\."i, host) ||
           occursin(r"^192\.168\."i, host) ||
           occursin(r"^169\.254\."i, host)
            return ExecutionResult("", "safe_http_request", false, "", 
                                 "URL cannot point to private network addresses", now(), 0.0)
        end
        
    catch e
        return ExecutionResult("", "safe_http_request", false, "", 
                             "Invalid URL format: " * string(e), now(), 0.0)
    end
    
    try
        response = HTTP.get(url_str; connect_timeout=5.0, read_timeout=10.0)
        success = response.status == 200
        output = String(response.body)
    catch e
        error_msg = string(e)
    end
    
    return ExecutionResult("", "safe_http_request", success, output, isempty(error_msg) ? nothing : error_msg, now(), 0.0)
end

function _execute_write_file(params::Dict{String,Any})::ExecutionResult
    path = get(params, "path", "")
    content = get(params, "content", "")
    error_msg = ""
    
    if isempty(path)
        return ExecutionResult("", "write_file", false, "", "No path provided", now(), 0.0)
    end
    
    allowed_base = get(ENV, "ITHERIS_DATA_DIR", joinpath(homedir(), "tmp"))
    if !startswith(abspath(path), allowed_base)
        return ExecutionResult("", "write_file", false, "", "Path outside allowed directory", now(), 0.0)
    end
    
    try
        mkpath(dirname(path))
        write(path, content)
        return ExecutionResult("", "write_file", true, "File written: $path", nothing, now(), 0.0)
    catch e
        return ExecutionResult("", "write_file", false, "", string(e), now(), 0.0)
    end
end

function _execute_read_file(params::Dict{String,Any})::ExecutionResult
    path = get(params, "path", "")
    if isempty(path)
        return ExecutionResult("", "read_file", false, "", "No path provided", now(), 0.0)
    end
    allowed_base = get(ENV, "ITHERIS_DATA_DIR", joinpath(homedir(), "tmp"))
    if !startswith(abspath(path), allowed_base)
        return ExecutionResult("", "read_file", false, "", "Path outside allowed directory", now(), 0.0)
    end
    try
        return ExecutionResult("", "read_file", true, read(path, String), nothing, now(), 0.0)
    catch e
        return ExecutionResult("", "read_file", false, "", string(e), now(), 0.0)
    end
end

function _execute_desktop_launch(params::Dict{String,Any})::ExecutionResult
    app = get(params, "app", "")
    allowed = Set(["xterm", "xdg-open"])
    if !(app in allowed)
        return ExecutionResult("", "desktop_launch", false, "", "Desktop app not in allowlist", now(), 0.0)
    end
    try
        run(`$app`)
        return ExecutionResult("", "desktop_launch", true, "launched $(app)", nothing, now(), 0.0)
    catch e
        return ExecutionResult("", "desktop_launch", false, "", string(e), now(), 0.0)
    end
end

function _execute_desktop_focus(params::Dict{String,Any})::ExecutionResult
    title = get(params, "title", "")
    if isempty(title)
        return ExecutionResult("", "desktop_focus", false, "", "No window title provided", now(), 0.0)
    end
    return ExecutionResult("", "desktop_focus", true, "focus request queued: $(title)", nothing, now(), 0.0)
end

function _execute_observe_cpu(params::Dict{String,Any})::ExecutionResult
    cpu = Sys.cpu_info()
    load = Float32(0.0)
    
    try
        if isfile("/proc/loadavg")
            load_line = split(read("/proc/loadavg", String))[1]
            load = parse(Float32, load_line)
        end
    catch
    end
    
    mem = Sys.total_memory() / 1024 / 1024
    output = "CPU load: $load, Memory: $(round(mem, digits=0)) MB, CPUs: $(length(cpu))"
    
    return ExecutionResult("", "observe_cpu", true, output, nothing, now(), 0.0)
end

function _execute_observe_network(params::Dict{String,Any})::ExecutionResult
    output = ""
    
    try
        if isfile("/proc/net/dev")
            lines = readlines("/proc/net/dev")
            output = join(lines[3:min(8, length(lines))], "\n")
        end
    catch e
        return ExecutionResult("", "observe_network", false, "", string(e), now(), 0.0)
    end
    
    return ExecutionResult("", "observe_network", true, output, nothing, now(), 0.0)
end

function _execute_observe_filesystem(params::Dict{String,Any})::ExecutionResult
    path = get(params, "path", "/")
    output = ""
    success = false
    error_msg = ""
    
    try
        statfs = stat(path)
        free_space = statfs.free
        total_space = statfs.size
        output = "Total: $total_space, Free: $free_space"
        success = true
    catch e
        error_msg = string(e)
    end
    
    return ExecutionResult("", "observe_filesystem", success, output, isempty(error_msg) ? nothing : error_msg, now(), 0.0)
end

function _execute_iot_controller(params::Dict{String,Any})::ExecutionResult
    if get(ENV, "ITHERIS_ENABLE_EXPERIMENTAL_CAPABILITIES", "false") != "true"
        return ExecutionResult("", "iot_controller", false, "", "IoT capability blocked by fail-closed policy (set ITHERIS_ENABLE_EXPERIMENTAL_CAPABILITIES=true to enable)", now(), 0.0)
    end
    return ExecutionResult("", "iot_controller", false, "", "IoT capability enabled flag set but executor backend is not wired", now(), 0.0)
end

function _execute_calendar(params::Dict{String,Any})::ExecutionResult
    if get(ENV, "ITHERIS_ENABLE_EXPERIMENTAL_CAPABILITIES", "false") != "true"
        return ExecutionResult("", "calendar", false, "", "Calendar capability blocked by fail-closed policy (set ITHERIS_ENABLE_EXPERIMENTAL_CAPABILITIES=true to enable)", now(), 0.0)
    end
    return ExecutionResult("", "calendar", false, "", "Calendar capability enabled flag set but executor backend is not wired", now(), 0.0)
end

function _execute_email_client(params::Dict{String,Any})::ExecutionResult
    if get(ENV, "ITHERIS_ENABLE_EXPERIMENTAL_CAPABILITIES", "false") != "true"
        return ExecutionResult("", "email_client", false, "", "Email capability blocked by fail-closed policy (set ITHERIS_ENABLE_EXPERIMENTAL_CAPABILITIES=true to enable)", now(), 0.0)
    end
    return ExecutionResult("", "email_client", false, "", "Email capability enabled flag set but executor backend is not wired", now(), 0.0)
end

function _execute_database_connector(params::Dict{String,Any})::ExecutionResult
    if get(ENV, "ITHERIS_ENABLE_EXPERIMENTAL_CAPABILITIES", "false") != "true"
        return ExecutionResult("", "database_connector", false, "", "Database capability blocked by fail-closed policy (set ITHERIS_ENABLE_EXPERIMENTAL_CAPABILITIES=true to enable)", now(), 0.0)
    end
    return ExecutionResult("", "database_connector", false, "", "Database capability enabled flag set but executor backend is not wired", now(), 0.0)
end

function execute!(req::ExecutionRequest, secret::Vector{UInt8})::ExecutionResult
    start_time = time()
    
    if !verify_token(req.auth_token, secret)
        error_msg = "Token verification failed"
        _audit_log(req.proposal_id, req.capability_id, false, (time() - start_time) * 1000, error_msg)
        return ExecutionResult(
            req.proposal_id,
            req.capability_id,
            false,
            "",
            error_msg,
            now(),
            (time() - start_time) * 1000
        )
    end
    
    cap = get_capability(req.capability_id)
    if isempty(cap)
        error_msg = "Unknown capability: $(req.capability_id)"
        _audit_log(req.proposal_id, req.capability_id, false, (time() - start_time) * 1000, error_msg)
        return ExecutionResult(
            req.proposal_id,
            req.capability_id,
            false,
            "",
            error_msg,
            now(),
            (time() - start_time) * 1000
        )
    end
    
    catalog_entry = get(CAPABILITY_CATALOG, req.capability_id, Dict("domain" => "unknown", "risk" => "unknown"))
    if STRICT_CONFIRMATION && get(catalog_entry, "risk", "low") in ("high", "critical")
        has_confirmation = get(req.parameters, "confirmed", false) === true
        if !has_confirmation
            error_msg = "Strict confirmation required for high-risk capability: $(req.capability_id)"
            _audit_log(req.proposal_id, req.capability_id, false, (time() - start_time) * 1000, error_msg)
            return ExecutionResult(req.proposal_id, req.capability_id, false, "", error_msg, now(), (time() - start_time) * 1000)
        end
    end

    result = try
        if req.capability_id == "safe_shell"
            cmd = get(req.parameters, "command", "")
            _execute_safe_shell(cmd, req.parameters)
        elseif req.capability_id == "safe_http_request"
            _execute_safe_http(req.parameters)
        elseif req.capability_id == "write_file"
            _execute_write_file(req.parameters)
        elseif req.capability_id == "read_file"
            _execute_read_file(req.parameters)
        elseif req.capability_id == "desktop_launch"
            _execute_desktop_launch(req.parameters)
        elseif req.capability_id == "desktop_focus"
            _execute_desktop_focus(req.parameters)
        elseif req.capability_id == "observe_cpu"
            _execute_observe_cpu(req.parameters)
        elseif req.capability_id == "observe_network"
            _execute_observe_network(req.parameters)
        elseif req.capability_id == "observe_filesystem"
            _execute_observe_filesystem(req.parameters)
        elseif req.capability_id == "list_processes"
            _execute_list_processes(req.parameters)
        elseif req.capability_id == "garbage_collect"
            _execute_garbage_collect(req.parameters)
        elseif req.capability_id == "optimize_disk"
            _execute_optimize_disk(req.parameters)
        elseif req.capability_id == "log_status"
            _execute_log_status(req.parameters)
        elseif req.capability_id == "iot_controller"
            _execute_iot_controller(req.parameters)
        elseif req.capability_id == "calendar"
            _execute_calendar(req.parameters)
        elseif req.capability_id == "email_client"
            _execute_email_client(req.parameters)
        elseif req.capability_id == "database_connector"
            _execute_database_connector(req.parameters)
        else
            ExecutionResult(req.proposal_id, req.capability_id, false, "", "Unimplemented capability", now(), 0.0)
        end
    catch e
        ExecutionResult(req.proposal_id, req.capability_id, false, "", string(e), now(), 0.0)
    end
    
    _audit_log(req.proposal_id, req.capability_id, result.success, (time() - start_time) * 1000, 
               result.error !== nothing ? result.error : "")
    
    ExecutionResult(
        req.proposal_id,
        req.capability_id,
        result.success,
        result.output,
        result.error,
        now(),
        (time() - start_time) * 1000
    )
end

export ExecutionRequest, ExecutionResult, get_capability, verify_token, execute!

end # module