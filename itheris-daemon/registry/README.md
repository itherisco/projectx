# ITHERIS Capability Registry

This directory contains the capability registry for the ITHERIS system.

## Current Implementation

**Status**: Basic Implementation (ToolRegistry.jl in adaptive-kernel)

The registry system is currently implemented via `ToolRegistry.jl` located in `adaptive-kernel/registry/ToolRegistry.jl`. This provides:

- Native tool registration for Julia capabilities
- Tool metadata tracking (risk levels, execution modes)
- OpenClaw tool endpoint integration
- Code interpreter capability registration

## Registry Structure (Current)

```
adaptive-kernel/registry/
└── ToolRegistry.jl         # Current registry implementation
```

**Note**: The documentation below describes a **planned future enhancement** - a comprehensive registry system with capabilities.json and claws (sandboxed plugins). This is not yet implemented. The current implementation uses ToolRegistry.jl for native tool registration only.

---

## Planned Future Features (Not Yet Implemented)

### Capability Registry (capabilities.json) - PLANNED

Master registry of all system capabilities:

```json
{
  "version": "1.0.0",
  "capabilities": {
    "file_system": {
      "id": "file_system",
      "name": "File System Operations",
      "version": "1.0.0",
      "trust_required": "STANDARD",
      "permissions": ["read", "write", "delete"],
      "sandboxed": false,
      "module": "adaptive-kernel/capabilities/FileSystem.jl"
    }
  }
}
```

### Claws (Sandboxed Plugins) - PLANNED

Claws are containerized extensions that:
- Run in isolated sandboxes
- Have explicit capability grants
- Are versioned and signed
- Can be hot-loaded/unloaded

### Current ToolRegistry.jl API

```julia
using .ToolRegistry

# Create registry
registry = ToolRegistry("http://localhost:3000")

# Register native tool
metadata = ToolMetadata(
    "tool_id",
    "Tool Name",
    :native,
    :low,
    :julia,
    nothing,
    "Description",
    ["param1", "param2"]
)
register_native_tool!(registry, metadata, capability_function)

# Register OpenClaw tool
register_openclaw_tool!(registry, metadata)

# List tools
tools = list_tools(registry)

# Check availability
is_available = is_tool_available(registry, "tool_id")

# Get metadata
metadata = get_tool_metadata(registry, "tool_id")

# Dispatch capability
result = dispatch_capability(registry, "capability_name", "arguments")
```

## Current Capabilities

### Code Interpreter

The code interpreter capability is registered by default:

- **Risk Level**: Critical
- **Execution Mode**: Sandboxed
- **Description**: Isolated code execution via ExecutionSandbox with WDT protection
- **Parameters**: code, language, timeout, memory_limit

## Related Components

- **OpenClawWorkflow.jl**: Located in `adaptive-kernel/sensory/`, provides workflow management with Warden oversight
- **ExecutionSandbox.jl**: Provides sandboxed execution environment for code

## Development Notes

For extending the registry system, see:
- `adaptive-kernel/registry/ToolRegistry.jl` - Current implementation
- `adaptive-kernel/sensory/OpenClawWorkflow.jl` - Workflow management
