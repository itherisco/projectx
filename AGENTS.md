# Agent Configuration

## Lint/Verification Commands

### Julia Syntax Check
```bash
julia -e 'Meta.parse(read("path/to/file.jl", String))' 2>&1
```

### Database Integrity Check
```bash
sqlite3 ~/.itheris/data/itheris_memory.db "PRAGMA integrity_check;"
```

### Rust Build/Test
```bash
cd itheris-daemon && cargo check
cargo test --manifest-path itheris-daemon/Cargo.toml
```

### Full Package Test
```bash
cd adaptive-kernel && julia --project=. -e 'using Pkg; Pkg.instantiate(); Pkg.test()'
```

### Clean Boot Command
```bash
cd adaptive-kernel && julia --project=. -e 'include("src/CognitiveRuntime.jl"); CognitiveRuntime.run_cognitive_runtime(sleep_seconds=2.0)'
```

## Recent Fixes

- 2026-06-06: Fixed syntax error in OnlineLearning.jl line 2349 - unindented `rm()` call wrapped in try/catch for WAL/SHM file cleanup during database recovery
- 2026-06-07: Fixed method overwriting error in types.jl - BrainConfig struct converted to @kwdef to support both positional and keyword constructors without precompilation conflicts
- 2026-06-08: Fixed BrainCore parametric type error in itheris_core_v2.jl - removed {L,V,P,PR,GQ,WP} type parameters that prevented default constructor generation
- 2026-06-17: Fixed SymbolicAssertion struct in NeuralSymbolicTranslator.jl - converted to @kwdef to support keyword argument construction for neural-symbolic integration
- 2026-06-17: Added Circuit Breaker pattern in CognitiveRuntime.jl with brace-based JSON extraction and raw output diagnostics for autoregressive trap prevention
- 2026-06-17: Resolved package dependency issues - ran Pkg.instantiate() and cleaned stale cache directories, all AdaptiveKernel tests passing
- 2026-06-18: Fixed PrecompileTools source file error - corrected UUID typo in Project.toml (aea7ce01→aea7be01), cleaned corrupted precompile caches in ~/.julia/compiled/v1.10/
- 2026-07-16: Fixed KnowledgeBase module integration - replaced stub definitions in CognitiveRuntime.jl with real module include and added add_constraint! function to KnowledgeBase.jl