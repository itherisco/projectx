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

## Recent Fixes

- 2026-06-06: Fixed syntax error in OnlineLearning.jl line 2349 - unindented `rm()` call wrapped in try/catch for WAL/SHM file cleanup during database recovery
- 2026-06-07: Fixed method overwriting error in types.jl - BrainConfig struct converted to @kwdef to support both positional and keyword constructors without precompilation conflicts
- 2026-06-08: Fixed BrainCore parametric type error in itheris_core_v2.jl - removed {L,V,P,PR,GQ,WP} type parameters that prevented default constructor generation
- 2026-06-15: Fixed GoalStatus enum in GoalSystem.jl - changed from multi-line `@enum GoalStatus begin ... end` to single-line `@enum GoalStatus PENDING ACTIVE COMPLETED ABANDONED SUSPENDED` for Julia 1.10 compatibility
- 2026-06-15: Fixed MemoryToGoal.jl function signatures to use `Goal` (imported from GoalSystem) instead of `GoalSystem.Goal` to resolve cross-module type mismatches
- 2026-06-15: Fixed test_neurosymbolic_integration.jl - corrected GoalGraph/Goal references to use MemoryToGoal module, fixed addRestrictedZone positional argument syntax