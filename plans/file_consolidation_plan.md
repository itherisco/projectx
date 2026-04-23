# File Consolidation Plan

## Executive Summary

This document identifies files that can be merged without creating new files. The analysis found **7 pairs of files** with similar module names that could potentially be consolidated.

---

## Identified Duplicate Modules

### 1. ActionEmitter
| File | Location | Purpose |
|------|----------|---------|
| [`legos/ActionEmitter.jl`](legos/ActionEmitter.jl) | legos/ | Autonomous action module for security scanning |
| [`adaptive-kernel/cognition/ActionEmitter.jl`](adaptive-kernel/cognition/ActionEmitter.jl) | adaptive-kernel/cognition/ | Sovereign action emission with FlowToken security |

**Recommendation:** Keep both as separate concerns - legos version is for scanning, cognition version is for brain actions. These serve different purposes.

---

### 2. Planner
| File | Location | Purpose |
|------|----------|---------|
| [`adaptive-kernel/planning/Planner.jl`](adaptive-kernel/planning/Planner.jl) | adaptive-kernel/planning/ | Basic planning |
| [`adaptive-kernel/autonomy/planner.jl`](adaptive-kernel/autonomy/planner.jl) | adaptive-kernel/autonomy/ | Autonomy-specific planner |

**Recommendation:** Merge into single module in `autonomy/planner.jl` since autonomy is the higher-level concern.

---

### 3. GoalEngine / GoalSystem
| File | Location | Purpose |
|------|----------|---------|
| [`adaptive-kernel/autonomy/goal_engine.jl`](adaptive-kernel/autonomy/goal_engine.jl) | adaptive-kernel/autonomy/ | Goal engine implementation |
| [`adaptive-kernel/cognition/goals/GoalSystem.jl`](adaptive-kernel/cognition/goals/GoalSystem.jl) | adaptive-kernel/cognition/goals/ | Cognitive goal system |

**Recommendation:** These have different purposes - goal_engine is for autonomy, GoalSystem is for cognition. Keep separate.

---

### 4. Memory
| File | Location | Purpose |
|------|----------|---------|
| [`adaptive-kernel/memory/Memory.jl`](adaptive-kernel/memory/Memory.jl) | adaptive-kernel/memory/ | Base memory module |
| [`adaptive-kernel/memory/SemanticMemory.jl`](adaptive-kernel/memory/SemanticMemory.jl) | adaptive-kernel/memory/ | Semantic memory |

**Recommendation:** These are related - consider merging SemanticMemory into Memory as submodules.

---

### 5. Resilience
| File | Location | Purpose |
|------|----------|---------|
| [`adaptive-kernel/resilience/Resilience.jl`](adaptive-kernel/resilience/Resilience.jl) | adaptive-kernel/resilience/ | Main resilience module |
| [`adaptive-kernel/resilience/CircuitBreaker.jl`](adaptive-kernel/resilience/CircuitBreaker.jl) | adaptive-kernel/resilience/ | Circuit breaker pattern |
| [`adaptive-kernel/resilience/CrashRecovery.jl`](adaptive-kernel/resilience/CrashRecovery.jl) | adaptive-kernel/resilience/ | Crash recovery |

**Recommendation:** These could be consolidated into single `Resilience.jl` module.

---

### 6. Consciousness
| File | Location | Purpose |
|------|----------|---------|
| [`adaptive-kernel/cognition/consciousness/Consciousness.jl`](adaptive-kernel/cognition/consciousness/Consciousness.jl) | adaptive-kernel/cognition/consciousness/ | Consciousness core |
| [`adaptive-kernel/cognition/consciousness/ConsciousnessMetrics.jl`](adaptive-kernel/cognition/consciousness/ConsciousnessMetrics.jl) | adaptive-kernel/cognition/consciousness/ | Metrics |
| [`adaptive-kernel/cognition/consciousness/ConsciousnessTelemetry.jl`](adaptive-kernel/cognition/consciousness/ConsciousnessTelemetry.jl) | adaptive-kernel/cognition/consciousness/ | Telemetry |
| [`adaptive-kernel/cognition/consciousness/ConsciousnessMetricsIntegration.jl`](adaptive-kernel/cognition/consciousness/ConsciousnessMetricsIntegration.jl) | adaptive-kernel/cognition/consciousness/ | Integration |

**Recommendation:** Consolidate into single Consciousness module with submodules.

---

### 7. Context / WorkingMemory
| File | Location | Purpose |
|------|----------|---------|
| [`adaptive-kernel/cognition/context/Context.jl`](adaptive-kernel/cognition/context/Context.jl) | adaptive-kernel/cognition/context/ | Context tracking |
| [`adaptive-kernel/cognition/context/WorkingMemory.jl`](adaptive-kernel/cognition/context/WorkingMemory.jl | adaptive-kernel/cognition/context/ | Working memory |

**Recommendation:** Merge into single Context module.

---

## Implementation Priority

1. **Low Risk / High Value:**
   - Merge `Planner` (planning/ + autonomy/)
   - Merge `Context` + `WorkingMemory`
   - Merge `Resilience` components

2. **Medium Risk:**
   - Consolidate `Consciousness*` modules
   - Merge `Memory` + `SemanticMemory`

3. **Keep Separate:**
   - `ActionEmitter` - different security contexts
   - `GoalEngine` / `GoalSystem` - different abstraction levels

---

## Summary

| Merge Action | Files Combined | Risk |
|--------------|-----------------|------|
| Planner | 2 | Low |
| Context | 2 | Low |
| Resilience | 3 | Low |
| Consciousness | 4 | Medium |
| Memory | 2 | Medium |
| **Total** | **13 files → 5 files** | |

**Net Reduction: 8 files can be eliminated through consolidation.**
