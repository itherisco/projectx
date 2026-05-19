# ============================================================================
# Core.jl - Backward Compatibility Wrapper (DEPRECATED)
# ============================================================================
# This file is kept for backward compatibility only.
# All actual implementation has been moved to itheris_core_v2.jl
#
# The itheris_core_v2.jl provides:
# - Type-safe structures (Experience, Thought structs)
# - Gradient failure circuit breaker for safety
# - Hierarchical planning system
# - Meta-goal system
# - Imaginary experiences
# - Introspection utilities
# - Reduced code from 1361 lines to 1013 lines
#
# Please use itheris_core_v2.jl directly for new development.
# ============================================================================

include("itheris_core_v2.jl")

# The ITHERISCore module and all exports are defined in itheris_core_v2.jl
# BrainHealth.cycle_count -> cycles alias is already implemented at line 367-372