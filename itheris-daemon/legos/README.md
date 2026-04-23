# ITHERIS Legos (Micro-Modules)

This directory contains lego modules - small, composable functional units.

## What are Legos?

Legos are:
- Single-purpose functional units
- Small (typically <100 lines)
- Composable - can be chained together
- Sandboxed - run in isolated environments
- Versioned and reusable

## Structure

```
legos/
├── README.md              # This file
├── manifest.toml          # Registry of available legos
├── [lego-name]/           # Individual lego directories
│   ├── lego.toml         # Lego manifest
│   ├── main.jl           # Implementation
│   └── test.jl           # Unit tests
```

## Lego Manifest (lego.toml)

```toml
[lego]
name = "http-get"
version = "1.0.0"
description = "Simple HTTP GET request"
author = "ITHERIS Team"
language = "julia"

[lego.interface]
inputs = ["url"]
outputs = ["status", "body", "headers"]

[lego.sandbox]
network = true
filesystem = "read-only"
memory_limit_mb = 64
timeout_seconds = 30

[lego.dependencies]
packages = ["HTTP", "JSON"]
```

## Example Lego

```julia
# legos/http-get/main.jl
using HTTP
using JSON

function execute(inputs::Dict)
    url = inputs["url"]
    
    response = HTTP.get(url; timeout=30)
    
    return Dict(
        "status" => response.status,
        "body" => String(response.body),
        "headers" => Dict(response.headers)
    )
end
```

## Chaining Legos

Legos can be composed into pipelines:

```toml
# pipeline.toml
[pipeline]
name = "fetch-and-parse"

[[pipeline.steps]]
lego = "http-get"
inputs = { url = "{{pipeline.url}}" }

[[pipeline.steps]]
lego = "json-parse"
inputs = { json = "{{step1.body}}" }

[[pipeline.steps]]
lego = "extract-field"
inputs = { data = "{{step2.parsed}}", field = "title" }
```

## Security

Each lego runs in a sandbox with:
- Memory limits (default 64MB)
- CPU time limits (default 30 seconds)
- Network restrictions per manifest
- Filesystem restrictions per manifest
- No access to other legos' memory

## Registry

The `manifest.toml` file maintains the registry:

```toml
[registry]
version = "1.0.0"

[[legos]]
name = "http-get"
version = "1.0.0"
path = "http-get/"
category = "network"

[[legos]]
name = "json-parse"
version = "1.0.0"
path = "json-parse/"
category = "data"
```

## Creating a Lego

1. Create directory: `mkdir legos/my-lego`
2. Create `lego.toml` manifest
3. Implement `main.jl` with `execute(inputs)` function
4. Add `test.jl` with unit tests
5. Register in `manifest.toml`

## Execution

```julia
using Legos

# Load lego
lego = Legos.load("http-get")

# Execute
result = Legos.execute(lego, Dict("url" => "https://api.example.com/data"))

# Chain legos
pipeline = Legos.create_pipeline(["http-get", "json-parse", "extract-field"])
result = Legos.run_pipeline(pipeline, Dict("url" => "..."))
```

## Categories

- `network` - HTTP, WebSocket, DNS operations
- `data` - Parsing, transformation, validation
- `file` - File I/O, compression, format conversion
- `text` - NLP, regex, string manipulation
- `crypto` - Hashing, encryption (limited)
- `system` - Process info, environment (restricted)

## Testing

Run lego tests:
```bash
cd legos/my-lego
julia test.jl
```

All legos must pass tests before being registered.

## Versioning

Legos follow semantic versioning:
- MAJOR: Breaking API changes
- MINOR: New features, backward compatible
- PATCH: Bug fixes, backward compatible

Multiple versions can coexist: `legos/http-get/1.0/`, `legos/http-get/1.1/`
