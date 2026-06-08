# Tool Registry for SuperNano
#
# Defines available tools for the LLM to use:
# - Web search
# - Code execution
# - File operations
# - System control
# - External APIs

module ToolRegistry

export Tool, ToolRegistry, register_tool, execute_tool, list_tools
export ToolResult, ToolError

using JSON, HTTP

in_offline_mode() = haskey(ENV, "JULIA_OFFLINE") || haskey(ENV, "ITHERIS_OFFLINE_MODE")

# ══════════════════════════════════════════════════════════════════════════════
# 1. TOOL DEFINITIONS
# ══════════════════════════════════════════════════════════════════════════════

struct ToolResult
    success::Bool
    output::String
    data::Dict{String, Any}
    execution_time_ms::Int
end

struct ToolError <: Exception
    tool_name::String
    message::String
end

struct Tool
    name::Symbol
    description::String
    parameters::Dict{String, Any}  # JSON schema
    handler::Function
    requires_approval::Bool
    timeout_seconds::Int
end

mutable struct ToolRegistry
    tools::Dict{Symbol, Tool}
    execution_history::Vector{Dict{String, Any}}
end

function ToolRegistry()
    return ToolRegistry(Dict{Symbol, Tool}(), Dict{String, Any}[])
end

function register_tool(registry::ToolRegistry, tool::Tool)
    registry.tools[tool.name] = tool
    println("Registered tool: $(tool.name)")
end

function list_tools(registry::ToolRegistry)
    return collect(values(registry.tools))
end

function get_tool(registry::ToolRegistry, name::Symbol)
    return get(registry.tools, name, nothing)
end

# ══════════════════════════════════════════════════════════════════════════════
# 2. TOOL EXECUTION
# ══════════════════════════════════════════════════════════════════════════════

function execute_tool(registry::ToolRegistry, name::Symbol, params::Dict;
                     approved::Bool=false)
    tool = get_tool(registry, name)
    
    if tool === nothing
        return ToolResult(false, "", Dict("error" => "Unknown tool: $name"), 0)
    end
    
    # Check approval
    if tool.requires_approval && !approved
        return ToolResult(false, "", Dict(
            "requires_approval" => true,
            "tool" => string(name),
            "params" => params,
        ), 0)
    end
    
    # Execute with timeout
    t0 = time()
    try
        result = tool.handler(params)
        elapsed = round(Int, (time() - t0) * 1000)
        
        # Log execution
        push!(registry.execution_history, Dict(
            "tool" => string(name),
            "params" => params,
            "result" => result,
            "time_ms" => elapsed,
            "timestamp" => string(now()),
        ))
        
        return ToolResult(true, string(result), Dict("result" => result), elapsed)
        
    catch e
        elapsed = round(Int, (time() - t0) * 1000)
        return ToolResult(false, "", Dict("error" => string(e)), elapsed)
    end
end

# ══════════════════════════════════════════════════════════════════════════════
# 3. WEB SEARCH TOOL
# ══════════════════════════════════════════════════════════════════════════════

function web_search_handler(params::Dict)
    if in_offline_mode()
        query = get(params, "query", "")
        return Dict(
            "query" => query,
            "error" => "Web search unavailable in offline mode",
            "status" => "offline_blocked",
            "hint" => "Set JULIA_OFFLINE=0 or unset ITHERIS_OFFLINE_MODE to enable web search",
        )
    end

    query = get(params, "query", "")
    max_results = get(params, "max_results", 5)
    
    # Use DuckDuckGo HTML interface (no API key needed)
    # In production, could use: SerpAPI, Bing API, or Google Custom Search
    
    encoded_query = HTTP.escapeuri(query)
    url = "https://html.duckduckgo.com/html/?q=$(encoded_query)"
    
    try
        response = HTTP.get(url, timeout=10)
        html = String(response.body)
        
        # Parse results (simplified)
        results = extract_search_results(html, max_results)
        
        return Dict(
            "query" => query,
            "results" => results,
            "source" => "duckduckgo",
        )
        
    catch e
        # Fallback: return search query for manual execution
        return Dict(
            "query" => query,
            "error" => "Web search failed: $e",
            "suggestion" => "Search manually: https://duckduckgo.com/?q=$(encoded_query)",
        )
    end
end

function extract_search_results(html::String, max_results::Int)
    # Simplified extraction - would use proper HTML parsing
    # Look for result titles and snippets
    results = []
    
    # Placeholder - real implementation would parse HTML
    push!(results, Dict(
        "title" => "Search results for query",
        "snippet" => "Please implement proper HTML parsing for production use",
        "url" => "https://duckduckgo.com",
    ))
    
    return results[1:min(max_results, length(results))]
end

function create_web_search_tool()
    description = in_offline_mode() ? 
        "Search the web for current information. DISABLED in offline mode." :
        "Search the web for current information. Use for facts, documentation, news."

    return Tool(
        :web_search,
        description,
        Dict(
            "type" => "object",
            "properties" => Dict(
                "query" => Dict("type" => "string", "description" => "Search query"),
                "max_results" => Dict("type" => "integer", "default" => 5),
            ),
            "required" => ["query"],
        ),
        web_search_handler,
        false,  # No approval needed
        15,     # 15 second timeout
    )
end

# ══════════════════════════════════════════════════════════════════════════════
# 4. CODE EXECUTION TOOLS
# ══════════════════════════════════════════════════════════════════════════════

function julia_exec_handler(params::Dict)
    code = get(params, "code", "")
    timeout = get(params, "timeout", 30)
    
    # Security: Only allow safe operations
    # Would use Sandbox.jl or similar in production
    
    # For now, return syntax check result
    try
        # Parse to check syntax
        Meta.parseall(code)
        return Dict(
            "status" => "syntax_ok",
            "code" => code[1:min(200, length(code))],
            "note" => "Full execution requires sandbox environment",
        )
    catch e
        return Dict(
            "status" => "syntax_error",
            "error" => string(e),
        )
    end
end

function create_julia_exec_tool()
    return Tool(
        :julia_exec,
        "Execute Julia code safely. Use for calculations, data processing, analysis.",
        Dict(
            "type" => "object",
            "properties" => Dict(
                "code" => Dict("type" => "string", "description" => "Julia code to execute"),
                "timeout" => Dict("type" => "integer", "default" => 30),
            ),
            "required" => ["code"],
        ),
        julia_exec_handler,
        true,  # Requires approval
        60,    # 60 second timeout
    )
end

function shell_exec_handler(params::Dict)
    command = get(params, "command", "")
    
    # Security: Whitelist safe commands only
    safe_commands = ["ls", "pwd", "cat", "echo", "grep", "head", "tail", "wc"]
    
    cmd_parts = split(command)
    if isempty(cmd_parts)
        return Dict("error" => "Empty command")
    end
    
    base_cmd = cmd_parts[1]
    
    if !(base_cmd in safe_commands)
        return Dict(
            "status" => "blocked",
            "reason" => "Command '$base_cmd' not in safe whitelist",
            "safe_commands" => safe_commands,
        )
    end
    
    # Execute safe command
    try
        result = readchomp(`$(split(command))`)
        return Dict(
            "status" => "success",
            "command" => command,
            "output" => result,
        )
    catch e
        return Dict(
            "status" => "error",
            "error" => string(e),
        )
    end
end

function create_shell_exec_tool()
    return Tool(
        :shell_exec,
        "Execute safe shell commands. Use for file operations, system queries.",
        Dict(
            "type" => "object",
            "properties" => Dict(
                "command" => Dict("type" => "string", "description" => "Shell command"),
            ),
            "required" => ["command"],
        ),
        shell_exec_handler,
        true,  # Requires approval
        10,
    )
end

# ══════════════════════════════════════════════════════════════════════════════
# 5. FILE OPERATION TOOLS
# ══════════════════════════════════════════════════════════════════════════════

function file_read_handler(params::Dict)
    path = get(params, "path", "")
    max_lines = get(params, "max_lines", 100)
    
    # Security: Check path is within allowed directories
    allowed_prefixes = [
        "$(homedir())/projectx",
        "~/projectx",
        pwd(),
    ]
    
    resolved_path = abspath(expanduser(path))
    
    allowed = any(startswith(resolved_path, prefix) for prefix in allowed_prefixes)
    
    if !allowed
        return Dict(
            "status" => "blocked",
            "reason" => "Path outside allowed directories",
            "path" => resolved_path,
        )
    end
    
    if !isfile(resolved_path)
        return Dict(
            "status" => "error",
            "error" => "File not found: $resolved_path",
        )
    end
    
    try
        lines = readlines(resolved_path)
        content = join(lines[1:min(max_lines, length(lines))], "\n")
        
        return Dict(
            "status" => "success",
            "path" => resolved_path,
            "content" => content,
            "total_lines" => length(lines),
            "returned_lines" => min(max_lines, length(lines)),
        )
    catch e
        return Dict(
            "status" => "error",
            "error" => string(e),
        )
    end
end

function create_file_read_tool()
    return Tool(
        :file_read,
        "Read file contents. Use for examining code, logs, documentation.",
        Dict(
            "type" => "object",
            "properties" => Dict(
                "path" => Dict("type" => "string", "description" => "File path"),
                "max_lines" => Dict("type" => "integer", "default" => 100),
            ),
            "required" => ["path"],
        ),
        file_read_handler,
        false,  # No approval for read-only
        5,
    )
end

# ══════════════════════════════════════════════════════════════════════════════
# 6. ITHERIS SYSTEM TOOLS
# ══════════════════════════════════════════════════════════════════════════════

function system_status_handler(params::Dict)
    # Query Itheris daemon status
    # Would use ZMQ/HTTP to query actual daemon
    
    return Dict(
        "daemon_running" => isfile("/tmp/itheris_daemon.pid"),
        "uptime" => "unknown",  # Would query actual status
        "active_sessions" => 0,  # Would query from session manager
        "capabilities_loaded" => ["NLP", "Voice", "Calendar", "Email"],
    )
end

function create_system_status_tool()
    return Tool(
        :system_status,
        "Check Itheris system status, uptime, and capabilities.",
        Dict(
            "type" => "object",
            "properties" => Dict(),
        ),
        system_status_handler,
        false,
        5,
    )
end

function capability_execute_handler(params::Dict)
    capability = get(params, "capability", "")
    action = get(params, "action", "")
    params_dict = get(params, "parameters", Dict())
    
    # Would route to actual capability system
    return Dict(
        "status" => "queued",
        "capability" => capability,
        "action" => action,
        "approval_required" => true,
    )
end

function create_capability_execute_tool()
    return Tool(
        :capability_execute,
        "Execute an Itheris capability (file ops, calendar, email, etc.). Requires approval.",
        Dict(
            "type" => "object",
            "properties" => Dict(
                "capability" => Dict("type" => "string", "enum" => ["files", "calendar", "email", "system"]),
                "action" => Dict("type" => "string"),
                "parameters" => Dict("type" => "object"),
            ),
            "required" => ["capability", "action"],
        ),
        capability_execute_handler,
        true,  # Requires approval
        30,
    )
end

# ══════════════════════════════════════════════════════════════════════════════
# 7. DEFAULT TOOL REGISTRY
# ══════════════════════════════════════════════════════════════════════════════

function create_default_registry()
    registry = ToolRegistry()
    
    # Information tools (no approval)
    register_tool(registry, create_web_search_tool())
    register_tool(registry, create_file_read_tool())
    register_tool(registry, create_system_status_tool())
    
    # Action tools (require approval)
    register_tool(registry, create_julia_exec_tool())
    register_tool(registry, create_shell_exec_tool())
    register_tool(registry, create_capability_execute_tool())
    
    return registry
end

# ══════════════════════════════════════════════════════════════════════════════
# 8. TOOL SCHEMA FOR LLM
# ══════════════════════════════════════════════════════════════════════════════

function get_tools_schema(registry::ToolRegistry)
    """
    Generate JSON schema for all tools (for LLM context).
    """
    tools = []
    
    for tool in values(registry.tools)
        push!(tools, Dict(
            "name" => string(tool.name),
            "description" => tool.description,
            "parameters" => tool.parameters,
            "requires_approval" => tool.requires_approval,
        ))
    end
    
    return tools
end

function format_tools_for_prompt(registry::ToolRegistry)
    """
    Format tools as text for inclusion in LLM prompt.
    """
    lines = ["Available tools:"]
    
    for tool in values(registry.tools)
        push!(lines, "")
        push!(lines, "TOOL: $(tool.name)")
        push!(lines, "  Description: $(tool.description)")
        push!(lines, "  Parameters: $(JSON.json(tool.parameters))")
        if tool.requires_approval
            push!(lines, "  ⚠️  REQUIRES USER APPROVAL")
        end
    end
    
    push!(lines, "")
    push!(lines, "To use a tool, respond with:")
    push!(lines, "TOOL: tool_name")
    push!(lines, "PARAMS: {\"param1\": \"value1\", ...}")
    
    return join(lines, "\n")
end

end # module ToolRegistry
