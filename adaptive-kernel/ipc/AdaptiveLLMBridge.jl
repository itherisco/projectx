module AdaptiveLLMBridge

using HTTP
using JSON3
using REPL

include("LocalLLMBridge.jl")

try
    include(joinpath(@__DIR__, "..", "registry", "ToolRegistry.jl"))
    using .ToolRegistry
    const HAS_REGISTRY = true
catch
    const HAS_REGISTRY = false
end

try
    include(joinpath(@__DIR__, "..", "capabilities", "CodeInterpreter.jl"))
    using .CodeInterpreter
    const HAS_CODE_INTERPRETER = true
catch
    const HAS_CODE_INTERPRETER = false
end
using .LocalLLMBridge

try
    include(joinpath(@__DIR__, "NanoLLMBridge.jl"))
    using .NanoLLMBridge
    const HAS_NANOLLM = true
catch
    const HAS_NANOLLM = false
end

const BACKEND_ORDER = ["nano", "ollama", "groq"]

function get_backend_order()
    order_str = get(ENV, "ITHERIS_LLM_BACKEND_ORDER", "nano,ollama,groq")
    return split(order_str, ",")
end

function is_available()::Bool
    for backend in get_backend_order()
        if backend == "nano" && HAS_NANOLLM
            try
                if NanoLLMBridge.is_available()
                    return true
                end
            catch
            end
        elseif backend == "ollama"
            # SECURITY: Check via socket file only, no HTTP call to prevent DNS connections
            # that would violate local-only policy after bootstrap grace period
            socket_path = get(ENV, "ITHERIS_OLLAMA_SOCKET", "")
            if !isempty(socket_path) && isfile(socket_path)
                return true
            end
            # Fallback: check if socket exists at default location
            if isfile("/tmp/ollama.sock")
                return true
            end
        elseif backend == "groq"
            api_key = get(ENV, "GROQ_API_KEY", "")
            if !isempty(api_key)
                return true
            end
        end
    end
    return false
end

function query(prompt::String; system::String="", max_tokens::Int=256, temperature::Float64=0.7)::String
    errors = []
    
    for backend in get_backend_order()
        try
            if backend == "nano" && HAS_NANOLLM
                if NanoLLMBridge.is_available()
                    return NanoLLMBridge.query(prompt; system, max_tokens, temperature)
                end
            elseif backend == "ollama"
                return ollama_query(prompt; system, max_tokens, temperature)
            elseif backend == "groq"
                # SECURITY: groq backend disabled in local-only mode
                if get(ENV, "ITHERIS_OFFLINE_MODE", "false") != "true" && get(ENV, "JULIA_OFFLINE", "false") != "true"
                    return groq_query(prompt; system, max_tokens, temperature)
                else
                    continue # Skip groq in offline mode
                end
            end
        catch e
            push!(errors, "$backend: $(typeof(e))")
            @warn "Backend $backend failed: $e"
            continue
        end
    end
    
    return "Error: All LLM backends failed. Tried: $(join(errors, ", "))"
end

function embed(text::String)::Vector{Float32}
    for backend in get_backend_order()
        try
            if backend == "nano" && HAS_NANOLLM
                if NanoLLMBridge.is_available()
                    return NanoLLMBridge.embed(text)
                end
            elseif backend == "ollama"
                return ollama_embed(text)
            elseif backend == "groq"
                # SECURITY: groq backend disabled in local-only mode
                if get(ENV, "ITHERIS_OFFLINE_MODE", "false") != "true" && get(ENV, "JULIA_OFFLINE", "false") != "true"
                    return groq_embed(text)
                else
                    continue # Skip groq in offline mode
                end
            end
        catch e
            @warn "Embed backend $backend failed: $e"
            continue
        end
    end
    return Float32[]
end

function speak(text::String)::Nothing
    for backend in get_backend_order()
        try
            if backend == "nano" && HAS_NANOLLM
                if NanoLLMBridge.is_available()
                    return NanoLLMBridge.speak(text)
                end
            end
        catch
        end
    end
    LocalLLMBridge.speak(text)
end

function get_active_backend()::String
    for backend in get_backend_order()
        if backend == "nano" && HAS_NANOLLM
            try
                if NanoLLMBridge.is_available()
                    return "nano"
                end
            catch
            end
        elseif backend == "ollama"
            # SECURITY: Check via socket file only, avoid HTTP calls that trigger DNS
            socket_path = get(ENV, "ITHERIS_OLLAMA_SOCKET", "")
            if !isempty(socket_path) && isfile(socket_path)
                return "ollama"
            end
            if isfile("/tmp/ollama.sock")
                return "ollama"
            end
        elseif backend == "groq"
            api_key = get(ENV, "GROQ_API_KEY", "")
            if !isempty(api_key)
                return "groq"
            end
        end
    end
    return "none"
end

"""
    extract_capability_calls(output::String)::Vector{Dict{String, Any}}

Extract CALL:capability_name tokens from LLM output.
Returns vector of Dict with :capability, :arguments fields.
Example: "CALL:observe_cpu" -> [Dict(:capability => "observe_cpu", :arguments => "")]
         "CALL:write_file:path=/tmp/test.txt" -> [Dict(:capability => "write_file", :arguments => "path=/tmp/test.txt")]
"""
function extract_capability_calls(output::String)::Vector{Dict{String, Any}}
    calls = Vector{Dict{String, Any}}()
    pattern = r"CALL:(\w+)(?::(.+))?"
    for match in eachmatch(pattern, output)
        capability = match[1]
        arguments = something(match[2], "")
        push!(calls, Dict(:capability => capability, :arguments => arguments))
    end
    return calls
end

"""
    format_perception(result::Dict{String, Any})::String

Format execution result as Perception token for LLM feedback.
Example: success -> "PERCEPTION:success:output..."
         failed -> "PERCEPTION:failed:error..."
"""
function format_perception(result::Dict{String, Any})::String
    if get(result, :success, false)
        output = get(result, :output, "")
        return "PERCEPTION:success:$output"
    else
        error_msg = get(result, :error, "Unknown error")
        return "PERCEPTION:failed:$error_msg"
    end
end

"""
    dispatch_capability(capability::String, arguments::String)::Dict{String, Any}

Dispatch a capability call to the appropriate handler.
Returns result dict with :success, :output, :error fields.
"""
function dispatch_capability(capability::String, arguments::String)::Dict{String, Any}
    try
        if capability == "code_interpreter" && HAS_CODE_INTERPRETER
            output = execute_code(arguments)
            return Dict(:success => true, :output => output, :error => "")
        elseif capability == "observe_cpu"
            output = execute_observe_cpu(arguments)
            return Dict(:success => true, :output => output, :error => "")
        elseif capability == "write_file"
            output = execute_write_file(arguments)
            return Dict(:success => true, :output => output, :error => "")
        elseif capability == "observe_filesystem"
            output = execute_observe_filesystem(arguments)
            return Dict(:success => true, :output => output, :error => "")
        elseif capability == "observe_network"
            output = execute_observe_network(arguments)
            return Dict(:success => true, :output => output, :error => "")
        elseif capability == "safe_shell"
            output = execute_safe_shell(arguments)
            return Dict(:success => true, :output => output, :error => "")
        elseif capability == "safe_http_request"
            output = execute_safe_http_request(arguments)
            return Dict(:success => true, :output => output, :error => "")
        else
            return Dict(:success => false, :output => "", :error => "Unknown capability: $capability")
        end
    catch e
        return Dict(:success => false, :output => "", :error => string(e))
    end
end

function execute_code(code::String)::String
    if HAS_CODE_INTERPRETER
        return eval(Meta.parse(code))
    else
        return "Code interpreter not available"
    end
end

function execute_observe_cpu(arguments::String)::String
    try
        include(joinpath(@__DIR__, "..", "capabilities", "observe_cpu.jl"))
        return observe_cpu_usage()
    catch e
        return "Error: $e"
    end
end

function execute_write_file(arguments::String)::String
    try
        include(joinpath(@__DIR__, "..", "capabilities", "write_file.jl"))
        path_match = match(r"path=(\S+)", arguments)
        content_match = match(r"content=(.+)$", arguments)
        if path_match !== nothing
            path = path_match[1]
            content = something(content_match !== nothing ? content_match[1] : "", "")
            return write_file(path, content)
        end
        return "Missing path parameter"
    catch e
        return "Error: $e"
    end
end

function execute_observe_filesystem(arguments::String)::String
    try
        include(joinpath(@__DIR__, "..", "capabilities", "observe_filesystem.jl"))
        return observe_filesystem()
    catch e
        return "Error: $e"
    end
end

function execute_observe_network(arguments::String)::String
    try
        include(joinpath(@__DIR__, "..", "capabilities", "observe_network.jl"))
        return observe_network()
    catch e
        return "Error: $e"
    end
end

function execute_safe_shell(arguments::String)::String
    try
        include(joinpath(@__DIR__, "..", "capabilities", "safe_shell.jl"))
        cmd_match = match(r"cmd=(\S+)", arguments)
        if cmd_match !== nothing
            return safe_execute(cmd_match[1])
        end
        return "Missing cmd parameter"
    catch e
        return "Error: $e"
    end
end

function execute_safe_http_request(arguments::String)::String
    try
        include(joinpath(@__DIR__, "..", "capabilities", "safe_http_request.jl"))
        url_match = match(r"url=(\S+)", arguments)
        if url_match !== nothing
            return safe_http_get(url_match[1])
        end
        return "Missing url parameter"
    catch e
        return "Error: $e"
    end
end

# SECURITY: groq functions are no-ops in local-only mode - requires external API
# These stubs prevent UndefinedFunction errors while blocking external network calls
function groq_query(_prompt::String; _system::String="", _max_tokens::Int=256, _temperature::Float64=0.7)::String
    return "LLM unavailable: Groq backend disabled in local-only mode"
end

function groq_embed(_text::String)::Vector{Float32}
    return Float32[]
end

export query, speak, embed, is_available, get_active_backend, extract_capability_calls, format_perception, dispatch_capability

end # module