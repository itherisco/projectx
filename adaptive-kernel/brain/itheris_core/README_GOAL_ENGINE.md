# Goal Engine - Zero-Allocation Autonomous System

Transforms ITHERIS from cognitive simulation into an autonomous system that decides **what to do next** without garbage collection pressure.

## Architecture: The Autonomous Loop

```
Observe
  ↓
Generate Goals (pre-allocated pool)
  ↓
Schedule Goals (in-place insertion sort)
  ↓
Create Plan (static templates)
  ↓
Execute
  ↓
Observe Outcome
  ↓
Evaluate (zero-allocation)
  ↓
Learn
  ↓
Update Memory
  ↓
Repeat
```

## Zero-Allocation Strategy

### Phase 1-2: Goal Generator
- `StateObservation` is immutable, stack-allocated
- `MetaGoal` pool pre-allocated at startup (5 slots)
- `generate_goals!()` mutates pool in-place, no allocations

### Phase 3: Goal Scheduler
- `ranked_indices` and `scores` vectors pre-allocated
- In-place insertion sort - no temporary arrays
- `schedule_goals!()` updates existing buffers

### Phase 5: Planner
- `TEMPLATES` constant dictionary (static action chains)
- `GoalPlan` mutable state tracks execution progress
- Templates selected by goal name, parameters bound at runtime

### Phase 7: Reality Feedback
- Pure functions `compute_prediction_error()`, `compute_reward()`
- No struct allocations, just arithmetic

## Usage

```julia
include("itheris_core_v2.jl")
include("goal_engine.jl")

using .ITHERISCore
using .GoalEngine

brain = initialize_brain()
workspace = create_goal_engine_workspace()

while true
    result = autonomous_cycle!(brain, workspace, get_system_state())
    sleep(1.0)
end
```

## Goal Generation Rules

| Condition | Generated Goal | Priority |
|-----------|--------------|----------|
| prediction_error > 0.30 | "Resolve Anomaly" | 0.95 |
| threat_score > 0.50 | "Security Investigation" | 1.00 |
| curiosity > 0.70 | "Explore Novel State" | 0.60 |
| cpu_load > 0.80 | "Investigate Resource Usage" | 0.85 |
| boredom > 0.60 | "Seek Novel Information" | 0.55 |

## Priority Scoring

```julia
score = priority × confidence × (1 / max(horizon, 1))
```

Shorter horizon = higher urgency = higher priority.