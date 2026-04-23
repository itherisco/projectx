# ITHERIS Plugins Directory

This directory is for plugin extensions to the ITHERIS system.

## Structure

```
plugins/
├── README.md           # This file
├── example/            # Example plugin template
│   ├── plugin.toml     # Plugin manifest
│   └── main.jl         # Plugin entry point
└── [plugin-name]/      # Individual plugin directories
```

## Plugin Manifest (plugin.toml)

```toml
[plugin]
name = "example-plugin"
version = "1.0.0"
description = "Example ITHERIS plugin"
author = "Your Name"
entry_point = "main.jl"

[plugin.dependencies]
required = []
optional = []

[plugin.trust]
level = "standard"  # blocked, restricted, standard, elevated, full
sandboxed = true

[plugin.capabilities]
permissions = ["file_read", "api_call"]
```

## Loading Plugins

Plugins are loaded by the PluginManager at runtime. To register a plugin:

1. Place plugin directory in this folder
2. Ensure plugin.toml is valid
3. Restart ITHERIS or use `PluginManager.load_plugin("plugin-name")`

## Security

All plugins run in sandboxed environments with trust levels enforced. Plugins cannot:
- Access system-level operations without ELEVATED trust
- Modify core kernel code
- Access user data without explicit permissions
- Escalate their own trust level

## Creating a Plugin

See the `example/` directory for a complete template.

## Plugin Lifecycle

1. **Discovery**: PluginManager scans this directory
2. **Validation**: plugin.toml parsed and verified
3. **Sandbox Creation**: Isolated environment prepared
4. **Loading**: Entry point executed in sandbox
5. **Registration**: Capabilities registered with kernel
6. **Runtime**: Plugin responds to events via message bus

## API Documentation

See `/docs/plugins/API.md` for full plugin development documentation.
