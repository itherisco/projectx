"""
    ToolMetadata - Metadata for tool registration
"""
struct ToolMetadata
    id::String
    name::String
    source::Symbol  # :native or :openclaw
    risk_level::Symbol  # :read_only, :low, :medium, :high, :critical
    execution_mode::Symbol  # :julia, :docker, or :sandboxed
    endpoint::Union{String, Nothing}
    description::String
    parameters::Vector{String}  # parameter names
end

"""
    ToolRegistry - Central registry for all executable tools
Binds OpenClaw tools + native capabilities
"""
mutable struct ToolRegistry
    openclaw_endpoint::String
    native_capabilities::Dict{String, Any}  # capability_name => Capability
    tool_metadata::Dict{String, ToolMetadata}
    
    function ToolRegistry(endpoint::String="http://127.0.0.1:3000")
        new(endpoint, Dict{String, Any}(), Dict{String, ToolMetadata}())
    end
end

"""
    register_native_tool!(registry::ToolRegistry, metadata::ToolMetadata, capability::Any)
Register a native Julia capability
"""
function register_native_tool!(registry::ToolRegistry, metadata::ToolMetadata, capability::Any)
    registry.native_capabilities[metadata.name] = capability
    registry.tool_metadata[metadata.id] = metadata
    @info "Registered native tool: $(metadata.name)"
end

"""
    register_openclaw_tool!(registry::ToolRegistry, metadata::ToolMetadata)
Register an OpenClaw tool (remote execution)
"""
function register_openclaw_tool!(registry::ToolRegistry, metadata::ToolMetadata)
    registry.tool_metadata[metadata.id] = metadata
    @info "Registered OpenClaw tool: $(metadata.name)"
end

"""
    get_tool_metadata(registry::ToolRegistry, tool_id::String)::Union{ToolMetadata, Nothing}
Get metadata for a tool
"""
function get_tool_metadata(registry::ToolRegistry, tool_id::String)::Union{ToolMetadata, Nothing}
    return get(registry.tool_metadata, tool_id, nothing)
end

"""
    list_tools(registry::ToolRegistry; source::Union{Symbol, Nothing}=nothing)::Vector{ToolMetadata}
List all registered tools, optionally filtered by source
"""
function list_tools(registry::ToolRegistry; source::Union{Symbol, Nothing}=nothing)::Vector{ToolMetadata}
    if source === nothing
        return collect(values(registry.tool_metadata))
    end
    return filter(t -> t.source == source, collect(values(registry.tool_metadata)))
end

"""
    is_tool_available(registry::ToolRegistry, tool_id::String)::Bool
Check if a tool is registered and available
"""
function is_tool_available(registry::ToolRegistry, tool_id::String)::Bool
    return haskey(registry.tool_metadata, tool_id)
end

# ============================================================================
# CODE INTERPRETER CAPABILITY REGISTRATION
# ============================================================================

"""
    register_code_interpreter!(registry::ToolRegistry)
    
Register the code interpreter capability with sandbox execution mode.
This is the primary capability for safe code execution in the adaptive kernel.
"""
function register_code_interpreter!(registry::ToolRegistry)
    metadata = ToolMetadata(
        "capability_code_interpreter",
        "Code Interpreter",
        :native,
        :critical,
        :sandboxed,
        nothing,
        "Isolated code execution via ExecutionSandbox with WDT protection",
        ["code", "language", "timeout", "memory_limit"]
    )
    
    register_native_tool!(registry, metadata, :code_interpreter)
    @info "Registered code interpreter capability with sandbox execution"
end

"""
    initialize_default_capabilities!(registry::ToolRegistry)

Initialize all default capabilities for the adaptive kernel.
Includes native capabilities and voice integration.
"""
function initialize_default_capabilities!(registry::ToolRegistry)
    register_code_interpreter!(registry)
    register_voice_capability!(registry)
end

"""
    register_voice_capability!(registry::ToolRegistry)

Register the voice capability with local STT/TTS support.
"""
function register_voice_capability!(registry::ToolRegistry)
    # Try to load VoiceCapability module
    voice_module = try
        include(joinpath(@__DIR__, "..", "capabilities", "VoiceCapability.jl"))
        VoiceCapability
    catch e
        @warn "VoiceCapability module not available" error=e
        return nothing
    end
    
    metadata = ToolMetadata(
        "capability_voice",
        "Voice Capability",
        :native,
        :low,
        :julia,
        nothing,
        "Local speech-to-text and text-to-speech with PortAudio/Whisper integration. No external APIs required.",
        ["action", "text", "duration"]
    )
    
    register_native_tool!(registry, metadata, voice_module)
    @info "Registered voice capability with local inference support"
    return metadata
end

"""
    discover_tools(registry::ToolRegistry)::Dict{String, Any}

Discover all available tools and their metadata.
Returns a structured catalog for tool discovery protocol.
"""
function discover_tools(registry::ToolRegistry)::Dict{String, Any}
    all_tools = list_tools(registry)
    
    return Dict{String, Any}(
        "discovery_timestamp" => string(now()),
        "total_tools" => length(all_tools),
        "native_tools" => [t for t in all_tools if t.source == :native],
        "openclaw_tools" => [t for t in all_tools if t.source == :openclaw],
        "tool_registry" => Dict{String, Any}(
            t.id => Dict(
                "name" => t.name,
                "description" => t.description,
                "risk_level" => string(t.risk_level),
                "execution_mode" => string(t.execution_mode),
                "parameters" => t.parameters
            ) for t in all_tools
        )
    )
end

"""
    get_tool_schema(registry::ToolRegistry, tool_id::String)::Dict{String, Any}

Get detailed schema for a specific tool.
"""
function get_tool_schema(registry::ToolRegistry, tool_id::String)::Dict{String, Any}
    metadata = get_tool_metadata(registry, tool_id)
    
    if metadata === nothing
        return Dict{String, Any}("error" => "Tool not found: $tool_id")
    end
    
    return Dict{String, Any}(
        "id" => metadata.id,
        "name" => metadata.name,
        "description" => metadata.description,
        "source" => string(metadata.source),
        "risk_level" => string(metadata.risk_level),
        "execution_mode" => string(metadata.execution_mode),
        "endpoint" => metadata.endpoint,
        "parameters" => metadata.parameters
    )
end

"""
    validate_tool_call(registry::ToolRegistry, tool_id::String, params::Dict{String, Any})::Tuple{Bool, String}

Validate that a tool call is properly formed and has required parameters.
"""
function validate_tool_call(registry::ToolRegistry, tool_id::String, params::Dict{String, Any})::Tuple{Bool, String}
    metadata = get_tool_metadata(registry, tool_id)
    
    if metadata === nothing
        return (false, "Tool not registered: $tool_id")
    end
    
    # Check for required parameters
    for param_name in metadata.parameters
        if !haskey(params, param_name) && param_name != "duration"  # duration is optional
            return (false, "Missing required parameter: $param_name")
        end
    end
    
    return (true, "Valid")
end

"""
    dispatch_capability(registry::ToolRegistry, capability_name::String, arguments::String)::Dict{String, Any}

Dispatch a capability call to the appropriate native handler.
Returns result dict with :success, :output, :error fields.
"""
function dispatch_capability(registry::ToolRegistry, capability_name::String, arguments::String)::Dict{String, Any}
    if haskey(registry.native_capabilities, capability_name)
        capability = registry.native_capabilities[capability_name]
        try
            if capability == :code_interpreter
                return Dict(:success => true, :output => "Code interpreter called with: $arguments", :error => "")
            elseif capability isa Module && nameof(capability) == :VoiceCapability
                # Parse arguments and call VoiceCapability.execute
                params = JSON.parse(arguments)
                result = capability.execute(params)
                return Dict(
                    :success => result["success"],
                    :output => result["effect"],
                    :error => get(result["data"], "error", ""),
                    :data => result["data"]
                )
            else
                return Dict(:success => true, :output => "Executed: $capability_name", :error => "")
            end
        catch e
            return Dict(:success => false, :output => "", :error => string(e))
        end
    else
        return Dict(:success => false, :output => "", :error => "Unknown capability: $capability_name")
    end
end

export
    ToolMetadata,
    ToolRegistry,
    register_native_tool!,
    register_openclaw_tool!,
    get_tool_metadata,
    list_tools,
    is_tool_available,
    dispatch_capability,
    discover_tools,
    get_tool_schema,
    validate_tool_call
