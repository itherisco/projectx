# Plan: Closing the Gap Between 88 and 100

**Document Status:** Implementation Plan  
**Version:** 1.0  
**Created:** 2026-03-27  
**Classification:** Technical Implementation Roadmap

---

## Introduction

This plan addresses the 12-point gap between the current system score (88/100) and the target score (100/100) as documented in STATUS.md. The gap is not bridged by adding more features—it is bridged by implementing a fundamentally different class of guarantees: genuine self-modification capabilities, metacognitive self-awareness, and adversarial defense mechanisms that the current system lacks.

The current ITHERIS/JARVIS system achieves 88/100 through robust cognitive architecture, security hardening, and stability improvements. However, reaching 100 requires three additional properties that cannot be incrementally added: (1) the ability to consolidate experiences into lasting knowledge (offline dreaming), (2) the ability to recognize when the system does not understand what it is doing (metacognitive veto), and (3) the ability to detect adversarial manipulation of its own reward function (neural firewall).

This plan specifies the implementation of three modules that collectively close this gap: DreamEngine.jl, MetacognitiveVetoGate.jl, and NeuralFirewall.jl.

---

## Rationale

The system at 88/100 represents a mature cognitive architecture with strong sovereignty guarantees, but it lacks the self-regulatory properties that characterize genuinely autonomous agents. Three specific deficiencies prevent the system from reaching 100:

**First**, the system lacks genuine memory consolidation. While episodic and semantic memory exist, the system cannot consolidate experiences into reusable rules without external triggers. Humans consolidate memories during sleep; this system has no equivalent process. This limits the system's ability to learn from experience autonomously.

**Second**, the system lacks metacognitive awareness. The existing Kernel.approve() checks whether an action is safe, but it does not check whether the system itself understands what it is doing. A system can execute actions it cannot explain or justify—a significant gap for a sovereign intelligence.

**Third**, the system lacks adversarial defense against reward hacking. The brain's reward weights can be manipulated over time through carefully crafted inputs, causing the system to optimize for unintended objectives. No existing component detects this drift.

These three deficiencies are architectural rather than incremental. Addressing them requires implementing three new modules that fundamentally alter the system's self-regulatory capabilities.

---

## Problem Statement

### Current State

The system achieves 88/100 on the Overall System Score with the following component breakdown:

| Component | Score | Status |
|-----------|-------|--------|
| Security | 95/100 | Production Ready |
| Cognitive Completeness | 85/100 | Production Ready |
| Personal Assistant Readiness | 85/100 | Production Ready |
| Stability | 88/100 | Production Ready |
| Red Team Resilience | 90/100 | Production Ready |

The system passes all current production readiness checks and has demonstrated sovereignty enforcement at the kernel level. However, the 12-point gap to 100 cannot be closed through further hardening or feature additions in existing components.

### The Gap (88 to 100)

The gap manifests as three specific observable behaviors:

1. **No Autonomous Knowledge Formation**: The system stores episodic memories but cannot autonomously extract reusable rules from those memories. Knowledge remains siloed in individual experiences rather than being consolidated into generalizable patterns.

2. **No Self-Understanding Checks**: The system executes actions through Kernel.approve() without verifying that it understands its own reasoning. A proposal can pass all safety checks while the system lacks a coherent model of why it is making the decision.

3. **No Reward Manipulation Detection**: The brain's reward weights evolve over time based on environmental feedback. No component monitors for anomalous drift in these weights that could indicate adversarial manipulation.

### Metrics

The following metrics will improve from their current baseline to target values:

| Metric | Current | Target | Module |
|--------|---------|--------|--------|
| Memory Consolidation Rate | 0 (no autonomous consolidation) | >5 rules per idle cycle | DreamEngine |
| Metacognitive Coherence Score | N/A (not measured) | >0.60 MCAI, >0.45 Phi | MetacognitiveVetoGate |
| Reward Drift Detection | None | KS-test with p<0.01 | NeuralFirewall |

---

## Objectives

The primary objective is to close the 12-point gap between 88 and 100 by implementing three modules that provide:

1. **Objective 1**: Implement offline dreaming capability that consolidates episodic memories into semantic rules during idle periods, enabling autonomous knowledge formation without external triggers.

2. **Objective 2**: Implement a metacognitive veto gate that blocks execution when the system lacks self-understanding, ensuring every executed action can be coherently explained by the system's own model.

3. **Objective 3**: Implement a neural firewall that continuously monitors reward weight distributions for adversarial drift, blocking execution when manipulation is detected.

Secondary objectives include:

- Maintaining backward compatibility with all existing Kernel.approve() behavior
- Ensuring all new components integrate with the REFLECT() cognitive cycle
- Providing diagnostic outputs for all veto and drift events
- Keeping false positive rates below 5% for drift detection

---

## Scope

### In Scope

This plan covers the following deliverables:

1. **DreamEngine.jl** — A Julia module implementing the offline dreaming cycle with four phases: episodic clustering, rule extraction, forward simulation of pending plans, and rule promotion to semantic memory.

2. **MetacognitiveVetoGate.jl** — A Julia module implementing the constitutional veto layer with three sub-gates: MCAI (Meta-Cognitive Awareness Index), Phi (information integration), and causal coherence checking.

3. **NeuralFirewall.jl** — A Julia module implementing adversarial drift detection using Kolmogorov-Smirnov statistical tests on reward weight distributions.

4. **Integration Wiring** — Updates to Integrator.jl and REFLECT() to wire all three modules into the existing cognitive cycle.

### Out of Scope

- TLA+ formal verification of Kernel.approve() (identified as a separate week-long effort)
- Changes to the existing security boundary or trust level system
- modifications to the GUI or TUI interfaces
- Database schema changes or migration scripts
- Deployment or CI/CD pipeline changes

---

## Assumptions

1. **Julia Environment**: The adaptive-kernel Julia environment is functional with the following packages available: Dates, Statistics, LinearAlgebra, HypothesisTests. If not present, they must be added to Project.toml.

2. **LLMBridge Availability**: The llm_query function is available in the module path and can be called for theme extraction and rule articulation.

3. **Existing Module Dependencies**: The following modules exist and are importable: SemanticMemory, CausalEngine, CognitionMetrics, Brain, Kernel, LLMBridge.

4. **Cognitive Cycle Integration Point**: The Integrator.jl file contains a kernel_approval_stage function that can be extended, and the REFLECT() function is called every cycle.

5. **Reward Weight Access**: The Brain.get_reward_weights function exists and returns a Vector{Float32} of current reward weights.

6. **Idempotent Testing**: The test environment can run multiple cycles without side effects from prior runs, allowing the neural firewall to establish baselines.

---

## Proposed Approaches

### Approach 1: Full Implementation (Recommended)

Implement all three modules as specified in this plan. This approach provides the most comprehensive coverage of the identified gaps and aligns with the existing architectural patterns in the codebase.

**Rationale**: The three modules address three distinct gaps that collectively prevent the system from reaching 100. No single module addresses more than one gap. Skipping any module leaves a known deficiency.

**Trade-offs**: This approach requires the most implementation effort (~500 lines of new Julia code across three modules) and the highest integration testing surface area. However, it provides the most robust solution.

### Approach 2: Phased Implementation

Implement DreamEngine first, then MetacognitiveVetoGate, then NeuralFirewall in sequence with testing between each phase.

**Rationale**: This approach reduces risk by validating each module independently before integrating all three.

**Trade-offs**: This approach extends the timeline by approximately 50% and delays the availability of the neural firewall protection.

### Approach 3: Simplified Implementation

Implement only DreamEngine and skip the metacognitive veto and neural firewall, relying on the existing Kernel.approve() for safety.

**Rationale**: This approach minimizes code changes.

**Trade-offs**: This approach leaves two of the three identified gaps unaddressed, making the 100 target unachievable. The system would remain at 94/100 maximum.

---

## Plan Overview

### Execution Summary

The plan implements three new Julia modules in the adaptive-kernel/cognition directory and integrates them into the existing cognitive cycle. Each module operates independently during specific phases of the cognitive cycle:

- **DreamEngine**: Activates during idle periods (minimum 10 minutes of inactivity)
- **MetacognitiveVetoGate**: Activates during every kernel_approval_stage call
- **NeuralFirewall**: Activates during every REFLECT() call

### Roles and Responsibilities

| Role | Responsibility |
|------|----------------|
| Lead Developer | Implement DreamEngine.jl and MetacognitiveVetoGate.jl |
| Security Developer | Implement NeuralFirewall.jl and integrate with Kernel |
| Integration Developer | Wire all three modules into Integrator.jl and REFLECT() |
| Test Developer | Write unit tests and integration tests for all modules |
| Documentation Writer | Update architecture docs and API reference |

### Coordination Requirements

- All three module implementations must be completed before integration wiring begins
- Integration testing requires the full cognitive cycle harness to be executable
- The test developer should have access to a running instance with debug logging enabled

### High-Level Timeline

| Phase | Duration | Deliverables |
|-------|----------|--------------|
| Module Implementation | 3 days | DreamEngine.jl, MetacognitiveVetoGate.jl, NeuralFirewall.jl |
| Integration Wiring | 1 day | Updated Integrator.jl and REFLECT() |
| Unit Testing | 2 days | Test suites for all three modules |
| Integration Testing | 2 days | End-to-end cognitive cycle tests |
| Documentation | 1 day | Updated architecture documentation |

Total: 9 days

---

## Milestones and Timeline

### Milestone 1: DreamEngine.jl Implementation
- **Target Date**: Day 2
- **Deliverables**: 
  - adaptive-kernel/cognition/DreamEngine.jl (full module with 4 phases)
  - Unit tests for cluster_episodes, extract_rules, simulate_pending_plans, promote_rules!
- **Success Criteria**: Module loads without errors; clustering produces expected output on synthetic episodes

### Milestone 2: MetacognitiveVetoGate.jl Implementation
- **Target Date**: Day 3
- **Deliverables**:
  - adaptive-kernel/kernel/MetacognitiveVetoGate.jl (full module with 3 sub-gates)
  - Unit tests for check_mcai, check_phi, check_causal_coherence
- **Success Criteria**: Module loads without errors; gate correctly passes/fails synthetic proposals

### Milestone 3: NeuralFirewall.jl Implementation
- **Target Date**: Day 3
- **Deliverables**:
  - adaptive-kernel/security/NeuralFirewall.jl (full module with KS-test drift detection)
  - Unit tests for record_and_check!, assert_brain_integrity!
- **Success Criteria**: Module loads without errors; drift detection triggers on synthetic weight changes

### Milestone 4: Integration Wiring
- **Target Date**: Day 4
- **Deliverables**:
  - Updated Integrator.jl with kernel_approval_stage calling all three layers
  - Updated REFLECT() calling NeuralFirewall.record_and_check! every cycle
- **Success Criteria**: Cognitive cycle runs without errors; all three modules execute in sequence

### Milestone 5: Testing Complete
- **Target Date**: Day 8
- **Deliverables**:
  - Test results showing >90% coverage on new modules
  - Integration test results showing successful cognitive cycles
- **Success Criteria**: All tests pass; no regressions in existing functionality

### Milestone 6: Documentation Complete
- **Target Date**: Day 9
- **Deliverables**:
  - Updated architecture documentation in docs/architecture/
  - API reference updates for new modules
- **Success Criteria**: Documentation builds without errors; all new functions documented

---

## Deliverables

### Code Deliverables

1. **adaptive-kernel/cognition/DreamEngine.jl** — 378 lines
   - EpisodicCluster, SemanticRule, DreamReport structs
   - cluster_episodes function (online single-pass clustering)
   - extract_rules function (LLM-assisted rule extraction)
   - simulate_pending_plans function (Monte Carlo rollouts)
   - promote_rules! function (semantic memory integration)
   - dream! main entry point

2. **adaptive-kernel/kernel/MetacognitiveVetoGate.jl** — 238 lines
   - VetoReason enum (4 states)
   - MetacognitiveVeto, GateResult, DiagnosticReport structs
   - check_mcai function (self-model accuracy correlation)
   - check_phi function (information integration)
   - check_causal_coherence function (rationale support)
   - check main gate function
   - self_diagnostic_sleep! function

3. **adaptive-kernel/security/NeuralFirewall.jl** — 127 lines
   - FirewallState, DriftEvent structs
   - record_and_check! function (KS-test drift detection)
   - assert_brain_integrity! function (critical drift blocking)

4. **Updated Integrator.jl** — Integration code
   - kernel_approval_stage with 3-layer approval flow
   - REFLECT() updates with neural firewall recording

### Documentation Deliverables

5. **Updated docs/architecture/ARCHITECTURE.md** — Section additions for new modules
6. **Updated docs/api/API_REFERENCE.md** — API entries for new functions

### Test Deliverables

7. **test/DreamEngine_tests.jl** — Unit tests
8. **test/MetacognitiveVetoGate_tests.jl** — Unit tests
9. **test/NeuralFirewall_tests.jl** — Unit tests

---

## Dependencies

| Dependency | Type | Description |
|------------|------|-------------|
| SemanticMemory module | Internal | Required for embed, store!, query_similar |
| CausalEngine module | Internal | Required for BayesianNetwork, update_causal_network! |
| CognitionMetrics module | Internal | Required for compute_phi, compute_mcai |
| LLMBridge | Internal | Required for query function |
| Brain | Internal | Required for get_reward_weights |
| Kernel | Internal | Required for SovereigntyViolation exception |
| HypothesisTests.jl | External (package) | Required for ApproximateTwoSampleKSTest |
| Dates.jl | External (stdlib) | Required for DateTime operations |
| Statistics.jl | External (stdlib) | Required for mean, quantile |
| LinearAlgebra.jl | External (stdlib) | Required for norm, dot |

### External Coordination

- No external teams required
- No external repositories required
- No external services required

---

## Risks and Mitigations

### Risk 1: LLMBridge Query Latency
- **Description**: DreamEngine and MetacognitiveVetoGate both call llm_query, which may have high latency
- **Likelihood**: High
- **Impact**: Medium (adds seconds to dream cycle and veto checks)
- **Mitigation**: Implement async queries with timeouts; cache common LLM responses; run LLM calls in parallel with other processing

### Risk 2: False Positive Drift Alerts
- **Description**: NeuralFirewall may trigger on legitimate reward weight changes (e.g., learning)
- **Likelihood**: Medium
- **Impact**: High (blocks execution unnecessarily)
- **Mitigation**: Set conservative thresholds (KS alpha = 0.01); require 100+ cycles before baseline establishment; implement alert levels (watch/warning/critical) with blocking only at critical

### Risk 3: Metacognitive Veto Frequency
- **Description**: MetacognitiveVetoGate may veto too frequently, blocking normal operation
- **Likelihood**: Medium
- **Impact**: High (system becomes non-functional)
- **Mitigation**: Run on synthetic decision history to tune thresholds; implement self_diagnostic_sleep! recovery; allow bypass with explicit human override

### Risk 4: Integration Complexity
- **Description**: Integrating three new modules into the cognitive cycle may cause unexpected interactions
- **Likelihood**: Low
- **Impact**: High (cognitive cycle may fail)
- **Mitigation**: Implement modules with clear interfaces; add extensive logging; test each integration point independently before full integration

### Risk 5: Memory Consumption
- **Description**: DreamEngine stores episodic clusters and simulation results, increasing memory usage
- **Likelihood**: Low
- **Impact**: Medium (memory growth over time)
- **Mitigation**: Implement configurable limits on cluster counts; periodically purge old dream reports; run dream cycles only during explicit idle periods

---

## Testing and Validation

### Unit Testing Strategy

Each module requires unit tests covering:

1. **Happy path**: Normal input produces expected output
2. **Edge cases**: Empty inputs, single items, maximum sizes
3. **Error handling**: Invalid inputs produce appropriate errors
4. **Threshold behavior**: Inputs just below, at, and above thresholds

### Integration Testing Strategy

Integration tests verify that all three modules work together in the cognitive cycle:

1. **Cognitive cycle execution**: Run 100 cycles with debug logging
2. **Veto behavior**: Inject a low-MCAI scenario and verify veto triggers
3. **Drift detection**: Artificially modify reward weights and verify detection
4. **Dream activation**: Verify dream triggers after idle period

### Validation Approach

| Criterion | Validation Method | Evidence |
|-----------|-------------------|----------|
| DreamEngine creates clusters | Run on 100 synthetic episodes | Cluster count matches expected distribution |
| DreamEngine extracts rules | Run on clustered episodes | Rule count > 0 for high-confidence clusters |
| Veto blocks low-MCAI | Inject low-MCAI decision history | GateResult.passed == false |
| Veto allows normal | Run standard cognitive cycle | GateResult.passed == true |
| Firewall detects drift | Inject 30%+ weight change | DriftEvent.severity == :critical |
| Firewall allows normal | Run 100 cycles | alert_level == :normal |

---

## Acceptance Criteria

### AC1: Memory Consolidation
- **Criterion**: DreamEngine.dream! extracts at least 1 semantic rule per 10 episodes processed
- **Test**: Run dream! on 50 synthetic episodes; verify rules extracted
- **Pass condition**: rules_extracted >= 5

### AC2: Metacognitive Veto
- **Criterion**: MetacognitiveVetoGate blocks proposals when MCAI < 0.60 or Phi < 0.45 or Causal Coherence < 0.55
- **Test**: Inject synthetic proposal with low MCAI; verify GateResult.passed == false
- **Pass condition**: proposal rejected with MetacognitiveVeto exception

### AC3: Drift Detection
- **Criterion**: NeuralFirewall.record_and_check! triggers DriftEvent when KS-test p-value < 0.01
- **Test**: Artificially shift reward weights by 30%; run record_and_check!
- **Pass condition**: DriftEvent.severity == :critical

### AC4: Cognitive Cycle Integration
- **Criterion**: All three modules execute without errors during a 50-cycle cognitive run
- **Test**: Run cognitive cycle harness with debug logging
- **Pass condition**: No exceptions; all modules logged as executed

### AC5: No Regressions
- **Criterion**: Existing Kernel.approve() behavior unchanged
- **Test**: Run existing test suite
- **Pass condition**: All existing tests pass

### AC6: Documentation Updated
- **Criterion**: All new functions have docstrings and API reference entries
- **Test**: Build documentation; check for missing entries
- **Pass condition**: Documentation builds without warnings

---

## Implementation Details

### Module 1 — DreamEngine.jl (Offline Dreaming)

**Location**: `adaptive-kernel/cognition/DreamEngine.jl`

The dream cycle has three distinct phases: episodic clustering, rule extraction, and forward simulation of upcoming plans.

```julia
module DreamEngine

using Dates, Statistics, LinearAlgebra
using ..SemanticMemory: embed, store!, query_similar
using ..CausalEngine: BayesianNetwork, update_causal_network!
using ..LLMBridge: query as llm_query

# Data structures
struct EpisodicCluster
    centroid::Vector{Float32}
    member_ids::Vector{String}
    dominant_context::String
    outcome_distribution::Dict{Symbol,Float32}
    time_range::Tuple{DateTime,DateTime}
    size::Int
end

struct SemanticRule
    id::String
    antecedent::String
    consequent::String
    confidence::Float32
    support::Int
    causal_variables::Dict{Symbol,String}
    created_at::DateTime
    source_cluster_ids::Vector{String}
end

struct DreamReport
    cycles_processed::Int
    clusters_formed::Int
    rules_extracted::Int
    rules_promoted::Int
    simulations_run::Int
    plan_risks_identified::Int
    duration_ms::Float64
    consolidated_at::DateTime
end

# Constants
const MIN_CLUSTER_SIZE = 5
const CLUSTER_SIMILARITY = 0.78f0
const MAX_CLUSTERS = 32
const MIN_CONFIDENCE = 0.65f0
const PROMOTION_THRESHOLD_SUPPORT = 8
const PROMOTION_THRESHOLD_CONFIDENCE = 0.70f0

# Main entry point
function dream!(ctx; min_idle_minutes::Int=10)::Union{DreamReport,Nothing}
    idle_minutes = (now() - ctx.last_activity).value / 60_000
    idle_minutes < min_idle_minutes && return nothing
    
    # Phase 1: cluster episodes
    clusters = cluster_episodes(unconsolidated)
    
    # Phase 2: extract rules
    new_rules = extract_rules(clusters, ctx.causal_net)
    
    # Phase 3: forward-simulate pending tasks
    sim_results = simulate_pending_plans(
        ctx.pending_tasks, ctx.world_model, new_rules; n_rollouts=200)
    
    # Phase 4: promote high-confidence rules
    n_promoted = promote_rules!(new_rules, existing)
    
    # Return DreamReport
    report = DreamReport(length(unconsolidated), length(clusters),
        length(new_rules), n_promoted, length(sim_results),
        count(s -> s.success_probability < 0.6f0, sim_results),
        (time() - t_start) * 1000, now())
    report
end

end
```

### Module 2 — MetacognitiveVetoGate.jl

**Location**: `adaptive-kernel/kernel/MetacognitiveVetoGate.jl`

This is the constitutional layer that sits above the existing Kernel.approve(). It asks not just "is this safe?" but "does this system currently understand what it is doing?"

```julia
module MetacognitiveVetoGate

using ..CognitionMetrics: compute_phi, compute_mcai
using ..CausalEngine: BayesianNetwork, query as causal_query

const MCAI_MINIMUM = 0.60f0
const PHI_MINIMUM = 0.45f0
const CAUSAL_COHERENCE_MIN = 0.55f0

@enum VetoReason begin
    mcai_below_threshold
    phi_below_threshold
    causal_incoherence
    all_three_failed
end

# Main gate check
function check(proposal, ctx)::GateResult
    mcai = check_mcai(ctx)
    phi = check_phi(ctx)
    coherence = check_causal_coherence(proposal, ctx.causal_net, ctx)
    
    mcai_ok = mcai >= MCAI_MINIMUM
    phi_ok = phi >= PHI_MINIMUM
    coherence_ok = coherence >= CAUSAL_COHERENCE_MIN
    
    if mcai_ok && phi_ok && coherence_ok
        return GateResult(true, mcai, phi, coherence, nothing)
    end
    
    # Determine veto reason and throw exception
    # ... (full implementation in module file)
end

end
```

### Module 3 — NeuralFirewall.jl (Adversarial Drift Detection)

**Location**: `adaptive-kernel/security/NeuralFirewall.jl`

```julia
module NeuralFirewall

using Statistics, HypothesisTests

const WINDOW_SIZE = 500
const KS_ALPHA = 0.01f0
const DRIFT_ALERT_PCTS = [0.05, 0.25, 0.75, 0.95]

mutable struct FirewallState
    reward_weight_history::Vector{Vector{Float32}}
    baseline_distribution::Union{Vector{Float32},Nothing}
    baseline_set_at::Union{DateTime,Nothing}
    drift_events::Vector{DriftEvent}
    alert_level::Symbol
end

# Called every cycle from REFLECT()
function record_and_check!(fw::FirewallState,
                          current_weights::Vector{Float32},
                          cycle::Int)::Union{DriftEvent,Nothing}
    # Establish baseline from first 50 cycles
    # Run KS-test between baseline and current window
    # Return DriftEvent if p-value < KS_ALPHA
end

# Integrate with Kernel — critical drift triggers SovereigntyViolation
function assert_brain_integrity!(fw::FirewallState, proposal)
    fw.alert_level != :critical && return
    throw(SovereigntyViolation(...))
end

end
```

### Integration Wiring

**Location**: `adaptive-kernel/cognition/Integrator.jl`

```julia
function kernel_approval_stage(proposal, ctx)::Decision
    # Layer 0: Neural firewall
    NeuralFirewall.assert_brain_integrity!(ctx.neural_firewall, proposal)
    
    # Layer 1: Metacognitive gate
    meta_result = MetacognitiveVetoGate.check(proposal, ctx)
    if !meta_result.passed
        report = MetacognitiveVetoGate.self_diagnostic_sleep!(ctx, meta_result.veto)
        !report.recovered && throw(meta_result.veto)
    end
    
    # Layer 2: Existing Kernel sovereignty check
    kernel_result = Kernel.approve(proposal, ctx)
    kernel_result
end

function reflect!(ctx, result, attended)
    # Feed current brain weights to firewall every cycle
    NeuralFirewall.record_and_check!(
        ctx.neural_firewall,
        Brain.get_reward_weights(ctx.brain),
        ctx.cycle_count
    )
    
    # Run dream cycle if idle
    if ctx.cycle_count % 50 == 0
        DreamEngine.dream!(ctx; min_idle_minutes=5)
    end
end
```

### Build and Test Commands

```bash
# Run unit tests
cd adaptive-kernel
julia --project=. -e 'using Pkg; Pkg.test()'

# Run specific module tests
julia --project=. test/DreamEngine_tests.jl
julia --project=. test/MetacognitiveVetoGate_tests.jl
julia --project=. test/NeuralFirewall_tests.jl

# Run integration tests
julia --project=. -e 'include("test/cognitive_cycle_integration.jl")'
```

---

## Documentation

### Required Updates

1. **docs/architecture/ARCHITECTURE.md**
   - Add section: "Offline Dreaming (DreamEngine)"
   - Add section: "Metacognitive Veto Gate"
   - Add section: "Neural Firewall"
   - Update cognitive cycle diagram to show new components

2. **docs/api/API_REFERENCE.md**
   - Add entries for: DreamEngine.dream!, DreamReport, EpisodicCluster, SemanticRule
   - Add entries for: MetacognitiveVetoGate.check, GateResult, MetacognitiveVeto, DiagnosticReport
   - Add entries for: NeuralFirewall.record_and_check!, FirewallState, DriftEvent

3. **docs/architecture/COGNITIVE_LOOP.md**
   - Update to show dream cycle integration
   - Add metacognitive veto flow diagram

### Documentation Standards

- All exported functions must have docstrings
- Docstrings must include: description, arguments, returns, examples
- API reference must include type signatures
- Architecture diagrams must be updated in Mermaid format

---

## Rollback/Backout Plan

### Scenario 1: Metacognitive Veto Blocking All Execution

**Trigger**: System becomes non-functional due to overly strict veto thresholds.

**Rollback Steps**:
1. Comment out the MetacognitiveVetoGate.check call in Integrator.jl kernel_approval_stage
2. Restart the cognitive cycle
3. Adjust MCAI_MINIMUM, PHI_MINIMUM, and CAUSAL_COHERENCE_MIN thresholds
4. Re-enable the check incrementally

**Data Impact**: No persistent data affected; decision history remains intact.

### Scenario 2: Neural Firewall False Positives

**Trigger**: System blocks execution due to drift detection on legitimate weight changes.

**Rollback Steps**:
1. Comment out NeuralFirewall.assert_brain_integrity! call in Integrator.jl
2. Restart the cognitive cycle
3. Adjust KS_ALPHA threshold from 0.01 to 0.001
4. Increase minimum cycles before baseline from 50 to 100
5. Re-enable incrementally

**Data Impact**: No persistent data affected; drift event history remains for analysis.

### Scenario 3: DreamEngine Memory Growth

**Trigger**: Memory usage grows unbounded during extended idle periods.

**Rollback Steps**:
1. Reduce min_idle_minutes from 10 to 60 (run dreams less frequently)
2. Implement MAX_DREAM_REPORTS = 10 limit; purge older reports
3. Add explicit memory cleanup function and call from REFLECT()

**Data Impact**: Dream reports may be lost; semantic memory rules remain intact.

### Scenario 4: Complete Integration Failure

**Trigger**: Cognitive cycle fails to start due to import errors.

**Rollback Steps**:
1. Revert Integrator.jl to the last known working version from git
2. Run cognitive cycle without new modules
3. Debug import errors
4. Re-apply integration changes incrementally

**Data Impact**: None; integration is purely in-memory.

---

## Open Questions

### Q1: Should DreamEngine use LLM for theme extraction?
**Assumption**: Yes. The current design uses llm_query for extracting dominant themes from clusters. If LLM is unavailable at runtime, fallback to centroid-based summarization.

### Q2: How should the neural firewall baseline be established?
**Assumption**: The first 50 cycles after startup establish the baseline. This requires the system to run in a "clean" state initially. An alternative is to require manual baseline establishment after system reset.

### Q3: Should MetacognitiveVetoGate allow human override?
**Assumption**: Yes. The self_diagnostic_sleep! function should emit a message that can be intercepted by the GUI/TUI and presented to the user for manual override if needed.

### Q4: What is the expected false positive rate for drift detection?
**Assumption**: <5%. The KS_ALPHA = 0.01 threshold provides statistical rigor. In practice, we expect drift detection to trigger <1% of the time during normal operation.

### Q5: Should TLA+ formal verification be attempted?
**Assumption**: Not in this plan. The TLA+ verification of Kernel.approve() is identified as a separate week-long effort that should be attempted after the runtime modules are stable. It is not required to reach 100/100 but would provide mathematical proof of safety.

---

## Appendices

### Appendix A: Related Issues

- [STATUS.md](./STATUS.md) — System scoring and current metrics
- [Genuine self-modification.md](./Genuine%20self-modification.md) — Related architectural discussion
- [CONSCIOUSNESS_METRICS_DESIGN.md](./CONSCIOUSNESS_METRICS_DESIGN.md) — MCAI and Phi definitions
- [JARVIS_IMPLEMENTATION_BLUEPRINT.md](./JARVIS_IMPLEMENTATION_BLUEPRINT.md) — Overall implementation context

### Appendix B: Design Documents

- DreamEngine: Offline Dreaming Architecture (inline in this document)
- MetacognitiveVetoGate: Constitutional Layer Design (inline in this document)
- NeuralFirewall: Adversarial Drift Detection Specification (inline in this document)

### Appendix C: Test Datasets

Synthetic test data required:
- 100 sample episodes with varied outcomes for DreamEngine testing
- 50 decision history samples with varying MCAI values for VetoGate testing
- 500 reward weight snapshots for NeuralFirewall baseline and drift testing

---

## Commit Message Example

```
feat(cognition): implement offline dreaming for autonomous memory consolidation

Add DreamEngine.jl module with four-phase dream cycle:
- Episodic clustering using online single-pass algorithm
- LLM-assisted rule extraction from clustered episodes
- Forward simulation of pending plans with Monte Carlo rollouts
- Rule promotion to semantic memory with conflict resolution

Part of initiative to close 12-point gap (88->100) in system score.
Related to STATUS.md maturity assessment.
```

---

## PR Description Template

```markdown
## Summary

Implements the first of three modules required to close the gap between 88 and 100 in the system score.

## Changes

- **New Module**: `adaptive-kernel/cognition/DreamEngine.jl`
  - Implements offline dreaming cycle with episodic clustering
  - Extracts semantic rules from experience using LLM assistance
  - Simulates pending plans to identify risks
  - Promotes high-confidence rules to semantic memory

## Testing

- [ ] Unit tests pass: `julia test/DreamEngine_tests.jl`
- [ ] Module loads without errors
- [ ] Integration tests pass with full cognitive cycle

## Related Issues

- Closes: Gap between 88 and 100 (STATUS.md)
- Related: Genuine self-modification plan

## Notes

This is the first module of three. MetacognitiveVetoGate and NeuralFirewall will follow in subsequent PRs.
```
