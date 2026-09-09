# cognition/CognitiveLoop.jl - Julia Cognitive Brain Loop at 136.1 Hz
# Phase 2: Complete cognitive cycle with energy management
# Pipeline: perception → world_model → memory → decision → action_proposal → send to Rust kernel
#
# 136.1 Hz = ~7.35ms per iteration

module CognitiveLoop

using Dates
using UUIDs
using Statistics
using Base.Threads
using ..Persistence.SqliteJournal
using JSON3

# Import existing cognitive infrastructure
include(joinpath(@__DIR__, "types.jl"))
using ..CognitionTypes

# Import sensory processing
include(joinpath(@__DIR__, "..", "sensory", "SensoryProcessing.jl"))
using .SensoryProcessing

# Import world model
include(joinpath(@__DIR__, "worldmodel", "WorldModel.jl"))
using .WorldModels

# Import decision spine
include(joinpath(@__DIR__, "spine", "DecisionSpine.jl"))
using .DecisionSpine

# Import attention
include(joinpath(@__DIR__, "attention", "Attention.jl"))
using .Attention

# Import emotions (for integration)
include(joinpath(@__DIR__, "feedback", "Emotions.jl"))
using .Emotions

# Import learning (for integration)
include(joinpath(@__DIR__, "learning", "OnlineLearning.jl"))
using .OnlineLearning

# Import metabolic controller (for integration)
include(joinpath(@__DIR__, "metabolic", "MetabolicController.jl"))
using .MetabolicController

# Import context module for multi-turn context (Stage 2)
include(joinpath(@__DIR__, "context", "Context.jl"))
using .Context

# Import goals
include(joinpath(@__DIR__, "goals", "GoalSystem.jl"))
using .GoalSystem

# Import brain for neural processing
include(joinpath(@__DIR__, "..", "brain", "Brain.jl"))
using .Brain

# Import Action Emitter
include(joinpath(@__DIR__, "ActionEmitter.jl"))
using .ActionEmitter

# Import Evolution Agent for self-modification
include(joinpath(@__DIR__, "..", "evolution", "EvolutionAgent.jl"))
using .EvolutionAgent

# Import Consciousness Telemetry for metrics recording
include(joinpath(@__DIR__, "..", "cognition", "consciousness", "ConsciousnessTelemetry.jl"))
using .ConsciousnessTelemetry

# Import ReasoningGate for security validation
include(joinpath(@__DIR__, "..", "..", "legos", "ReasoningGate.jl"))
using .ReasoningGate

# Import IPC for Rust kernel communication
include(joinpath(@__DIR__, "..", "kernel", "ipc", "IPC.jl"))
using .IPC

# Import kernel types
include(joinpath(@__DIR__, "..", "types.jl"))
using ..SharedTypes

# ── Memory guardrails (COGNITIVE COMPACTION phase 2) ──────────────────────
include(joinpath(@__DIR__, "..", "memory", "MemoryGuardrails.jl"))
using .MemoryGuardrails

# ============================================================================
# CONSTANTS
# ============================================================================

# 136.1 Hz timing
const COGNITIVE_FREQUENCY_HZ = 136.1
const CYCLE_DURATION_MS = 1000.0 / COGNITIVE_FREQUENCY_HZ  # ~7.35ms
const CYCLE_DURATION_SEC = CYCLE_DURATION_MS / 1000.0

# Energy thresholds
const ENERGY_CRITICAL = 0.15f0
const ENERGY_LOW = 0.30f0
const ENERGY_RECOVERY = 0.70f0

# ============================================================================
# COGNITIVE STATE
# ============================================================================

"""
    CognitiveState - Main state for the 136.1 Hz cognitive loop

# Fields
- `energy::Float32`: Current energy level (0.0-1.0)
- `last_cycle_time::UInt64`: Nanosecond timestamp of last cycle
- `mode::Symbol`: Current cognitive mode (:active, :idle, :dreaming, :recovery)
- `cycle_count::UInt64`: Total number of completed cycles
- `perception::Perception`: Current perception state
- `affective_state::AffectiveState`: Current emotional state
- `learning_state::LearningState`: Current learning state
- `attention_focus::Vector{String}`: Currently attended items
- `active_goals::Vector{Goal}`: Currently active goals
- `world_model::WorldModelState`: Internal world model
- `sensory_buffer::SensoryBuffer`: Input sensory buffer

# Stage 2 - Multi-turn Context (NEW):
- `conversation_context::ConversationContext`: Multi-turn conversation history
- `working_memory::WorkingMemoryBuffer`: Short-term working memory
- `context_window::ContextWindow`: Context window optimization
"""
mutable struct CognitiveState
    # Core state
    energy::Float32
    last_cycle_time::UInt64
    mode::Symbol
    cycle_count::UInt64

    # Perception and processing
    perception::Perception
    sensory_buffer::SensoryBuffer

    # Cognitive modules
    affective_state::AffectiveState
    learning_state::LearningState
    metabolic_state::MetabolicState  # Integrated metabolic controller
    attention_focus::Vector{String}

    # Goals and planning
    active_goals::Vector{Goal}
    goal_context::Vector{Float32}

    # World model
    world_model::WorldModelState

    # Timing
    avg_cycle_time_ms::Float32
    max_cycle_time_ms::Float32

    # IPC connection
    ipc_channel::Union{IPCChannel, Nothing}

    # Brain
    brain_input::Union{BrainInput, Nothing}
    brain_output::Union{BrainOutput, Nothing}

    # === STAGE 2: Multi-turn Context ===
    conversation_context::ConversationContext  # Conversation history
    working_memory::WorkingMemoryBuffer       # Short-term working memory
    context_window::ContextWindow              # Context window optimization

    # === STAGE 3: Self-Evolution ===
    stuck_detection_count::Int               # Consecutive low-confidence cycles
    last_synthesis_cycle::UInt64              # Last cycle where synthesis occurred
    stuck_threshold::Int                       # Threshold for triggering synthesis

    # === CONSCIOUSNESS TELEMETRY ===
    consciousness_history::Vector{Any}         # Consciousness metric snapshots
    decision_history::Vector{Dict}             # Decision outcome history for MCAI

    # === EVOLUTION AGENT ===
    evolution_cycle_count::Int               # Track evolution check cycles
    evolution_history::Vector{Dict}            # History of evolution events
    reflection_events::Vector{Dict}          # Events for failure analysis
    last_failed_module::Symbol               # Track last module with failures

    function CognitiveState()
        new(
            1.0f0,                          # energy
            0x0,                            # last_cycle_time
            :active,                        # mode
            0x0,                            # cycle_count
            Perception(),                   # perception
            SensoryBuffer(),               # sensory_buffer
            AffectiveState(),              # affective_state
            LearningState(),               # learning_state
            initialize_metabolism(),       # metabolic_state (integrated)
            String[],                      # attention_focus
            Goal[],                        # active_goals
            zeros(Float32, 8),             # goal_context
            WorldModelState(),             # world_model
            0.0f0,                         # avg_cycle_time_ms
            0.0f0,                         # max_cycle_time_ms
            nothing,                       # ipc_channel
            nothing,                        # brain_input
            nothing,                         # brain_output
            # Stage 2: Multi-turn context
            ConversationContext(),         # conversation_context
            WorkingMemoryBuffer(),         # working_memory
            ContextWindow(),                # context_window
            # Stage 3: Self-evolution
            0,                              # stuck_detection_count
            0x0,                            # last_synthesis_cycle
            10,                             # stuck_threshold
            # Consciousness telemetry
            [],                             # consciousness_history
            Dict[],                         # decision_history
            # Evolution agent
            0,                              # evolution_cycle_count
            Dict[],                         # evolution_history
            Dict[],                         # reflection_events
            :none                           # last_failed_module
        )
    end
end

# ============================================================================
# COGNITIVE CYCLE - Main 136.1 Hz Loop
# ============================================================================

"""
    cognition_cycle(state::CognitiveState, raw_input::Dict)::ActionProposal

Run one complete cognitive cycle at 136.1 Hz.
Pipeline: perception → world_model → memory → decision → action_proposal → send to Rust kernel
"""
function cognition_cycle(state::CognitiveState, raw_input::Dict)::ActionProposal
    start_time = time_ns()

    # Update cycle count
    state.cycle_count += 1

    # === STEP 0: METABOLIC TICK (136.1 Hz) ===
    # Update metabolic state at the start of each cognitive cycle
    # This applies energy constraints to all subsequent operations
    operations = apply_metabolic_constraints(state.metabolic_state)

    # Sync cognitive state energy with metabolic state
    state.energy = state.metabolic_state.energy

    # Update cognitive mode based on metabolic mode
    if state.metabolic_state.mode == MODE_DREAMING
        state.mode = :dreaming
    elseif state.metabolic_state.mode == MODE_CRITICAL
        if state.mode != :critical
            ActionEmitter.emit("STATE_CHANGE", "System memory is critical. Initiating self-preservation protocols.", speak=true)
        end
        state.mode = :critical
    elseif state.metabolic_state.mode == MODE_RECOVERY
        state.mode = :recovery
    elseif state.metabolic_state.energy >= ENERGY_RECOVERY
        state.mode = :active
    else
        state.mode = :idle
    end

    # === STEP 0.5: STAGE 2 - MULTI-TURN CONTEXT PROCESSING ===
    # Extract user message from raw_input and add to conversation context
    if haskey(raw_input, "user_message") || haskey(raw_input, "message")
        user_msg = get(raw_input, "user_message", get(raw_input, "message", ""))
        if !isempty(user_msg)
            add_user_message!(state.conversation_context, user_msg)
            @debug "Added user message to conversation context" turn=state.conversation_context.turn_count
        end
    elseif haskey(raw_input, "input")
        # Alternative key for user input
        user_input = raw_input["input"]
        if user_input isa String && !isempty(user_input)
            add_user_message!(state.conversation_context, user_input)
        end
    end

    # Optimize context window periodically
    if state.cycle_count % 10 == 0
        update_summary!(state.conversation_context, state.context_window)
    end

    # === STEP 1: Sensory Processing ===
    processed_sensory = process_sensory_input(state.sensory_buffer, raw_input)

    # === STEP 2: Perception Formation ===
    update_perception!(state.perception, processed_sensory)

    # === STEP 3: Emotional Modulation (Connect Emotions to main loop) ===
    # Update affective state based on current perception and metabolic state
    # Trigger emotional responses based on system state
    if state.energy < ENERGY_CRITICAL
        # Critical energy - fear response
        update_emotion!(state.affective_state, :threat, Float32(0.8))
    elseif state.energy < ENERGY_LOW
        # Low energy - concern
        update_emotion!(state.affective_state, :threat, Float32(0.4))
    elseif state.perception.confidence > 0.8f0
        # High confidence - satisfaction
        update_emotion!(state.affective_state, :goal_achieved, state.perception.confidence)
    else
        # Normal state - curiosity
        update_emotion!(state.affective_state, :novelty, Float32(0.3))
    end

    # Apply emotional modulation to perception confidence (bounded to max 30%)
    emotional_modulation = apply_emotional_modulation(state.perception.confidence, state.affective_state)

    # Decay emotions over time
    decay_emotions!(state.affective_state)

    # === STEP 4: Attention Selection ===
    attention_weights = compute_attention(state.perception, state.affective_state)
    state.attention_focus = select_attended_items(attention_weights, 5)

    # === STEP 5: World Model Update ===
    perception_vector = build_perception_vector(state.perception)
    state.world_model = update_world_model(state.world_model, perception_vector)

    # === STEP 6: Goal Evaluation ===
    state.active_goals = evaluate_active_goals(state.active_goals, state.perception, state.energy)
    state.goal_context = build_goal_context(state.active_goals)

    # === STEP 7: Brain Inference ===
    # Prepare brain input with emotional modulation AND multi-turn context
    # STAGE 2: Include context vector from conversation history
    context_vector = build_context_vector(state.conversation_context, state.working_memory)

    # Combine perception vector with context vector
    full_perception = vcat(perception_vector, context_vector)

    brain_input = BrainInput(
        full_perception;
        goal_context=state.goal_context,
        recent_rewards=get_recent_rewards(state.perception),
        time_budget_ms=Float32(CYCLE_DURATION_MS * 0.5)  # Use half the cycle for thinking
    )
    state.brain_input = brain_input

    # Run brain inference (this would normally call the neural brain)
    # For now, we create a fallback proposal
    brain_output = infer_brain_fallback(brain_input, state.affective_state)
    state.brain_output = brain_output

    # === STEP 8: Decision Generation with Emotional Weighting ===
    # Emotional state now causally modulates proposal confidence in Step 10

    # === STEP 9: Online Learning Integration (Connect OnlineLearning to main loop) ===
    # Update learning state based on outcomes and metabolic state
    # Learning is gated by metabolic state (apply_metabolic_gating! is called internally)
    experience = build_learning_experience(state.perception, brain_output, state.affective_state)

    # Persist experience to SQLite database for long-term memory
    # Throttled to every 50 cycles (~0.37s) to eliminate hot-loop (136.1 Hz = 7.35ms) SQLite disk I/O thrashing and heap churn
    if state.cycle_count % 50 == 0
        try
            db = SqliteJournal.get_database()
            SqliteJournal.write_experience(
                db,
                "learning_experience",
                experience,
                source="brain",
                tags=["learning", "cognitive_loop"],
                confidence=get(experience, :confidence, 0.5)
            )
        catch e
            @warn "Failed to persist experience to SQLite journal: $e"
        end
    end

    # Only attempt learning if energy is sufficient and we have valid experience
    if state.energy > ENERGY_LOW && haskey(experience, :input) && haskey(experience, :target)
        learning_success = incremental_update!(nothing, experience, state.learning_state)

        # Process metabolic feedback based on learning outcome
        if learning_success
            process_metabolic_feedback!(state.metabolic_state, true, state.learning_state.confidence)
        else
            process_metabolic_feedback!(state.metabolic_state, false, 0.0f0)
        end
    end

    # === STEP 10: Action Proposal Generation ===
    proposal = generate_action_proposal(
        brain_output,
        state.perception,
        state.affective_state,
        state.cycle_count
    )

    # === STAGE 3: Stuck Detection & Self-Evolution Trigger ===
    stuck_triggered = update_stuck_detection!(state, proposal.confidence)

    if stuck_triggered
        @info "STUCK DETECTED: Triggering self-evolution synthesis"
              cycle=state.cycle_count
              stuck_count=state.stuck_detection_count
        proposal = handle_stuck_state(state, raw_input, proposal)
    end

    # === STAGE 2: Store proposal in working memory for context across cycles ===
    store_working!(
        state.working_memory,
        "last_proposal",
        Dict(
            "capability" => proposal.capability_id,
            "confidence" => proposal.confidence,
            "reasoning" => proposal.reasoning,
            "cycle" => state.cycle_count
        );
        priority=0.7f0  # Higher priority for recent proposals
    )

    # Add system response to conversation context
    response_content = "[Action: $(proposal.capability_id)] $(proposal.reasoning)"
    add_system_message!(state.conversation_context, response_content; metadata=Dict(:confidence => proposal.confidence))

    # === STEP 11: METABOLIC UPDATE (136.1 Hz tick) ===
    # Update metabolic state based on operations performed this cycle
    # This tracks energy consumption and recovery
    update_metabolism!(state.metabolic_state, operations)

    # === STEP 11: SECURITY VALIDATION via ReasoningGate ===
    # Validate action proposal before sending to kernel
    if isdefined(ReasoningGate, :validate_action_proposal)
        verdict = ReasoningGate.validate_action_proposal(proposal)
        if !verdict.allowed
            @warn "Action blocked by ReasoningGate: $(verdict.reason)"
            # Create a fallback "observe" proposal with zero confidence
            proposal = ActionProposal(
                "observe",
                0.0f0,
                0.0f0,
                0.0f0,
                0.0f0,
                "Blocked: $(verdict.reason)"
            )
        end
    end

    # === STEP 12: Send to Rust Kernel for Approval ===
    if state.ipc_channel !== nothing
        send_to_kernel(state.ipc_channel, proposal)
    end

    # === STEP 13: Update Timing Metrics ===
    cycle_time_ns = time_ns() - start_time
    cycle_time_ms = Float32(cycle_time_ns / 1_000_000.0)

    # Running average of cycle time
    state.avg_cycle_time_ms = 0.9f0 * state.avg_cycle_time_ms + 0.1f0 * cycle_time_ms
    state.max_cycle_time_ms = max(state.max_cycle_time_ms, cycle_time_ms)

    # Update last cycle time
    state.last_cycle_time = start_time

    # === STEP 14: CONSCIOUSNESS TELEMETRY ===
    # Record consciousness metrics snapshot
    try
        ctx_dict = Dict(
            :consciousness_history => get(state, :consciousness_history, []),
            :current_proposals => [proposal],
            :decision_cycle => nothing,
            :last_decision => proposal,
            :decision_history => get(state, :decision_history, []),
            :last_coherence => proposal.confidence,
            :last_synergy => state.affective_state.confidence,
            :last_prediction_error => 1.0f0 - proposal.confidence,
            :cycle_count => state.cycle_count,
            :turn_count => get(state, :turn_count, 0),
            :working_memory_size => length(state.working_memory.entries),
            :conflict_rounds => 0,
            :gws => 0.5f0,
            :ife => 0.5f0,
            :wmc => 0.5f0,
            :bci => brain_output.confidence,
            :sma => state.affective_state.confidence,
            :ccs => proposal.confidence,
            :kba => 0.5f0,
            :cdi => 0.5f0,
            :tcs => 0.5f0
        )
        ConsciousnessTelemetry.record_snapshot!(ctx_dict)
        # Store updated history back in state
        state.consciousness_history = ctx_dict[:consciousness_history]
    catch e
        @debug "Consciousness telemetry recording failed" error=e
    end

    # === STEP 15: EVOLUTION AGENT (every 100 cycles) ===
    try
        ctx_dict = Dict(
            :evolution_cycle_count => get(state, :evolution_cycle_count, 0),
            :reflection_events => get(state, :reflection_events, []),
            :last_failed_module => get(state, :last_failed_module, :none),
            :decision_history => state.decision_history,
            :evolution_history => get(state, :evolution_history, [])
        )

        result = EvolutionAgent.maybe_propose_modification!(ctx_dict)

        # Update state with any changes
        state.evolution_cycle_count = ctx_dict[:evolution_cycle_count]
        if result !== nothing
            @info "EvolutionAgent completed" proposal_id=result["proposal_id"]
        end
    catch e
        @debug "EvolutionAgent failed" error=e
    end

    # === GUARDRAIL: compact unbounded history buffers (every 10 cycles) ===
    # Runs at 1/10th of the 136.1 Hz loop rate → ~13.6 Hz trim overhead.
    # Keeps consciousness_history/decision_history/evolution_history bounded.
    if state.cycle_count % 10 == 0
        MemoryGuardrails.compact_history!(state)
    end

    return proposal
end

"""
    infer_brain_fallback - Fallback brain inference when neural brain unavailable
"""
function infer_brain_fallback(brain_input::BrainInput, affective_state::AffectiveState)::BrainOutput
    # Simple heuristic-based inference as fallback
    # In production, this would call the actual neural brain

    actions = ["observe", "plan", "execute", "learn", "reflect"]
    confidence = 0.5f0 + 0.3f0 * affective_state.confidence
    value_estimate = 0.5f0
    uncertainty = 0.3f0 + 0.2f0 * (1.0f0 - affective_state.confidence)

    return BrainOutput(
        actions;
        confidence=confidence,
        value_estimate=value_estimate,
        uncertainty=uncertainty,
        reasoning="Fallback inference with emotional modulation"
    )
end

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================

"""
    process_sensory_input - Process raw sensory input into processed features
"""
function process_sensory_input(buffer::SensoryBuffer, raw_input::Dict)::ProcessedSensory
    # Extract features from raw input
    visual = get(raw_input, "visual", zeros(Float32, 4))
    auditory = get(raw_input, "auditory", zeros(Float32, 4))
    telemetry = get(raw_input, "telemetry", zeros(Float32, 4))

    # Normalize and combine
    unified = vcat(visual, auditory, telemetry)

    return ProcessedSensory(unified, 1.0f0, Symbol("default"))
end

"""
    update_perception! - Update perception state from processed sensory
"""
function update_perception!(perception::Perception, processed::ProcessedSensory)
    # Map processed sensory to perception fields
    # This is a simplified mapping
    perception.confidence = processed.confidence

    # Add telemetry to system state
    for (i, val) in enumerate(processed.unified_perception)
        perception.system_state["sensor_$i"] = val
    end
end

"""
    compute_emotional_weight - Compute emotional influence on decision making
"""
function compute_emotional_weight(affective::AffectiveState)::Float32
    # Emotional influence is bounded to max 30%
    # Positive emotions increase exploration, negative increase caution
    base_weight = 0.1f0

    valence_effect = affective.valence * 0.1f0
    arousal_effect = affective.arousal * 0.05f0

    return clamp(base_weight + valence_effect + arousal_effect, 0.0f0, 0.3f0)
end

"""
    build_learning_experience - Build learning experience from current cycle with proper format
    for incremental_update! function
"""
function build_learning_experience(
    perception::Perception,
    brain_output::BrainOutput,
    affective_state::AffectiveState
)::Dict
    # Build perception vector as input
    input = build_perception_vector(perception)

    # Use brain output action as target (one-hot encoded would be ideal)
    action_idx = 1
    if length(brain_output.proposed_actions) > 0
        action_idx = parse(Int, split(string(brain_output.proposed_actions[1]), "")[1]) + 1
    end
    target = Float32[action_idx]

    # Calculate reward from brain output
    reward = brain_output.value_estimate

    return Dict(
        :input => input,
        :target => target,
        :reward => reward,
        :done => false,
        :confidence => brain_output.confidence,
        :emotional_influence => compute_value_modulation(affective_state),
        :timestamp => time_ns()
    )
end

"""
    build_experience - Build learning experience from current cycle
"""
function build_experience(perception::Perception, brain_output::BrainOutput)::Dict
    return Dict(
        "perception" => perception,
        "brain_output" => brain_output,
        "timestamp" => time_ns()
    )
end

"""
    generate_action_proposal - Generate final action proposal
"""
function generate_action_proposal(
    brain_output::BrainOutput,
    perception::Perception,
    affective_state::AffectiveState,
    cycle_count::UInt64
)::ActionProposal
    # Select top action from brain output
    action = length(brain_output.proposed_actions) > 0 ?
              brain_output.proposed_actions[1] : "observe"

    # Adjust confidence with emotional modulation (CONNECTED CAUSALLY)
    modulated_confidence = apply_emotional_modulation(brain_output.confidence, affective_state)

    # Simple cost/reward estimation
    predicted_cost = 0.1f0
    predicted_reward = brain_output.value_estimate

    # Risk based on uncertainty and emotional state
    # High arousal/low dominance increases perceived risk
    arousal_risk = affective_state.arousal * 0.2f0
    dominance_safety = (1.0f0 - affective_state.dominance) * 0.1f0
    risk = clamp(brain_output.uncertainty + arousal_risk + dominance_safety, 0.0f0, 1.0f0)

    reasoning = "Cycle $cycle_count: $(brain_output.reasoning) [affective_valence=$(round(affective_state.valence, digits=2))]"

    return ActionProposal(
        action,
        clamp(modulated_confidence, 0.0f0, 1.0f0),
        predicted_cost,
        predicted_reward,
        risk,
        reasoning
    )
end

"""
    send_to_kernel - Send action proposal to Rust kernel via IPC
"""
function send_to_kernel(ipc::IPCChannel, proposal::ActionProposal)
    try
        proposal_dict = Dict(
            "capability_id" => proposal.capability_id,
            "confidence" => proposal.confidence,
            "predicted_cost" => proposal.predicted_cost,
            "predicted_reward" => proposal.predicted_reward,
            "risk" => proposal.risk,
            "reasoning" => proposal.reasoning
        )

        send_proposal(ipc, proposal_dict)
    catch e
        # Log error but don't crash - IPC failure shouldn't stop cognition
        @error "Failed to send proposal to kernel" exception=e
    end
end

# ============================================================================
# COGNITIVE LOOP RUNNER
# ============================================================================

"""
    run_cognitive_loop - Run the 136.1 Hz cognitive loop continuously

# Arguments
- `state::CognitiveState`: Initial cognitive state
- `input_channel::Channel{Dict}`: Channel for receiving input
- `output_channel::Channel{ActionProposal}`: Channel for sending output
- `duration_sec::Float64`: Duration to run (0 = infinite)
"""
function run_cognitive_loop(
    state::CognitiveState,
    input_channel::Channel{Dict},
    output_channel::Channel{ActionProposal};
    duration_sec::Float64=0.0
)
    start_time = time_ns()
    target_cycle_ns = UInt64(CYCLE_DURATION_SEC * 1e9)

    while true
        cycle_start = time_ns()

        # Check duration limit
        if duration_sec > 0.0
            elapsed = (time_ns() - start_time) / 1e9
            if elapsed >= duration_sec
                break
            end
        end

        # Try to get input (non-blocking)
        raw_input = try
            isready(input_channel) ? take!(input_channel) : Dict()
        catch
            Dict()
        end

        # Run cognitive cycle
        proposal = cognition_cycle(state, raw_input)

        # Send output
        try
            put!(output_channel, proposal)
        catch
            # Channel full - skip this output
        end

        # Sleep to maintain 136.1 Hz frequency
        elapsed_ns = time_ns() - cycle_start
        if elapsed_ns < target_cycle_ns
            sleep_ns(target_cycle_ns - elapsed_ns)
        end
    end
end

"""
    sleep_ns - Sleep for specified nanoseconds (Windows compatible)
"""
function sleep_ns(ns::UInt64)
    if ns > 0
        # Convert to seconds (fractional)
        sec = ns / 1e9
        if sec > 0.001
            sleep(sec)
        else
            # For very short sleeps, spin-wait
            spin_wait(ns)
        end
    end
end

function spin_wait(ns::UInt64)
    target = time_ns() + ns
    while time_ns() < target
        # Spin
    end
end

# ============================================================================
# STATE MANAGEMENT
# ============================================================================

"""
    create_cognitive_state - Create initial cognitive state
"""
function create_cognitive_state()::CognitiveState
    return CognitiveState()
end

"""
    reset_cognitive_state! - Reset cognitive state to initial values
"""
function reset_cognitive_state!(state::CognitiveState)
    state.energy = 1.0f0
    state.mode = :active
    state.cycle_count = 0
    state.avg_cycle_time_ms = 0.0f0
    state.max_cycle_time_ms = 0.0f0
    state.attention_focus = String[]
    state.active_goals = Goal[]

    # Reset metabolic state
    state.metabolic_state = initialize_metabolism()
end

"""
    get_cognitive_summary - Get summary of cognitive state
"""
function get_cognitive_summary(state::CognitiveState)::Dict
    return Dict(
        "energy" => state.energy,
        "mode" => state.mode,
        "cycle_count" => state.cycle_count,
        "avg_cycle_time_ms" => state.avg_cycle_time_ms,
        "max_cycle_time_ms" => state.max_cycle_time_ms,
        "attention_focus" => state.attention_focus,
        "active_goals" => length(state.active_goals),
        "affective_state" => get_affective_summary(state.affective_state),
        "metabolic_state" => get_metabolic_summary(state.metabolic_state)
    )
end

# ============================================================================
# STAGE 3: SELF-EVOLUTION - STUCK DETECTION
# ============================================================================

const STUCK_CONFIDENCE_THRESHOLD = 0.3f0

"""
    update_stuck_detection! - Update stuck detection counter based on proposal confidence

Returns true if stuck threshold has been reached and synthesis should be triggered.
"""
function update_stuck_detection!(state::CognitiveState, confidence::Float32)::Bool
    if confidence < STUCK_CONFIDENCE_THRESHOLD
        state.stuck_detection_count += 1
        @debug "Low confidence detected" confidence=confidence stuck_count=state.stuck_detection_count
    else
        # Reset stuck counter on successful proposal
        if state.stuck_detection_count > 0
            @debug "Confidence recovered, resetting stuck counter" confidence=confidence
        end
        state.stuck_detection_count = 0
    end

    return state.stuck_detection_count >= state.stuck_threshold
end

"""
    handle_stuck_state - Handle the stuck state by triggering self-evolution

This function is called when the system detects it cannot handle a task.
It triggers the ScriptSynthesizer to generate and execute new code.
"""
function handle_stuck_state(
    state::CognitiveState,
    raw_input::Dict,
    current_proposal::ActionProposal
)::ActionProposal
    @info "Handling stuck state - initiating self-evolution"
          cycle=state.cycle_count
          stuck_count=state.stuck_detection_count

    # Update last synthesis cycle
    state.last_synthesis_cycle = state.cycle_count

    # Extract task information from raw_input
    task_description = get(raw_input, "user_message",
                 get(raw_input, "message",
                 get(raw_input, "input", "unknown task")))

    # Try to synthesize and execute new code
    result = try_synthesize_and_execute(state, task_description)

    if result["success"]
        @info "Self-evolution synthesis successful"
              script_id=get(result, "script_id", "unknown")

        # Reset stuck counter after successful synthesis
        state.stuck_detection_count = 0

        # Send autonomous notification to user
        notify_autonomous_action(task_description, result)

        # Return the synthesized action
        return ActionProposal(
            result["action_id"],
            0.9f0,
            0.1f0,
            1.0f0,
            0.1f0,
            "Self-evolved: $(result["reasoning"])"
        )
    else
        @warn "Self-evolution synthesis failed" error=get(result, "error", "unknown")

        # Keep the original proposal but mark it as fallback
        return ActionProposal(
            current_proposal.capability_id,
            current_proposal.confidence * 0.5f0,
            current_proposal.predicted_cost,
            current_proposal.predicted_reward,
            min(1.0f0, current_proposal.risk + 0.3f0),
            current_proposal.reasoning * " [fallback after synthesis failure]"
        )
    end
end

# ============================================================================
# STAGE 3: SELF-EVOLUTION - IMPORTS AND INTEGRATION
# ============================================================================

# Import ScriptSynthesizer for dynamic code generation
try
    include(joinpath(@__DIR__, "agents", "ScriptSynthesizer.jl"))
    using .ScriptSynthesizer
    const _SYNTHESIZER_AVAILABLE = true
catch e
    const _SYNTHESIZER_AVAILABLE = false
    @warn "ScriptSynthesizer not available: $e"
end

# Import ScriptMemory for procedural memory
try
    include(joinpath(@__DIR__, "..", "memory", "ScriptMemory.jl"))
    using .ScriptMemory
    const _SCRIPTMEMORY_AVAILABLE = true
catch e
    const _SCRIPTMEMORY_AVAILABLE = false
    @warn "ScriptMemory not available: $e"
end

# Global script memory store (lazy initialized)
const _script_memory_store = Ref{Union{ScriptMemoryStore, Nothing}}(nothing)

function _get_script_memory()::ScriptMemoryStore
    if _script_memory_store[] === nothing
        _script_memory_store[] = ScriptMemory.create_script_memory()
    end
    return _script_memory_store[]
end

"""
    try_synthesize_and_execute - Attempt to synthesize and execute new code

This function uses ScriptSynthesizer to generate new code when the system
detects it's stuck and cannot handle a task with existing capabilities.
"""
function try_synthesize_and_execute(state::CognitiveState, task_description::String)::Dict
    result = Dict{String, Any}(
        "success" => false,
        "error" => "ScriptSynthesizer not available"
    )

    if !_SYNTHESIZER_AVAILABLE
        return result
    end

    try
        # First, check if we have a similar script in memory
        if _SCRIPTMEMORY_AVAILABLE
            memory = _get_script_memory()
            similar_scripts = ScriptMemory.recall_similar_scripts(memory, task_description; max_results=3)

            if !isempty(similar_scripts)
                @info "Found similar scripts in memory" count=length(similar_scripts)
                # Use the most relevant existing script instead of synthesizing new one
                best_script = similar_scripts[1]
                return Dict(
                    "success" => true,
                    "script_id" => best_script.id,
                    "action_id" => "recalled_$(best_script.id)",
                    "reasoning" => "Recalled from memory: $(best_script.task_type)",
                    "from_memory" => true
                )
            end
        end

        # Create synthesizer agent and synthesize new code
        synthesizer = ScriptSynthesizer.create_synthesizer()
        synthesis_result = ScriptSynthesizer.synthesize_and_execute(synthesizer, task_description)

        if synthesis_result["success"] && _SCRIPTMEMORY_AVAILABLE
            # Store successful synthesis in memory
            memory = _get_script_memory()
            script_content = get(synthesis_result, "script", "")

            task_type = _infer_task_type(task_description)
            script_id = ScriptMemory.store_successful_script!(
                memory,
                task_type,
                task_description,
                script_content,
                get(synthesis_result, "language", "julia")
            )
        end

        return synthesis_result

    catch e
        result["error"] = string(e)
        @warn "Synthesis failed" error=e
    end

    return result
end

"""
    _infer_task_type - Infer the task type from the task description
"""
function _infer_task_type(task_description::String)::String
    desc_lower = lowercase(task_description)

    if occursin("http") || occursin("request") || occursin("url")
        return "http_request"
    elseif occursin("parse") || occursin("json") || occursin("xml")
        return "data_parsing"
    elseif occursin("file") || occursin("read") || occursin("write")
        return "file_operation"
    elseif occursin("compute") || occursin("calculate") || occursin("math")
        return "computation"
    elseif occursin("search") || occursin("find") || occursin("lookup")
        return "search"
    elseif occursin("database") || occursin("sql") || occursin("query")
        return "database"
    else
        return "generic"
    end
end

"""
    notify_autonomous_action - Notify user after autonomous action completes
"""
function notify_autonomous_action(task::String, result::Dict)
    try
        # Use Rust IPC to send notification via kernel
        if _SYNTHESIZER_AVAILABLE
            if result["success"]
                msg = "🎯 I solved: $task"
                if haskey(result, "from_memory") && result["from_memory"]
                    msg = "🧠 Recalled solution for: $task"
                end
                @info "Autonomous action notification" message=msg
            else
                msg = "⚠️ Failed to solve: $task - $(get(result, "error", "unknown error"))"
                @warn "Autonomous action failed" message=msg
            end
        end
    catch e
        @warn "Failed to send notification" error=e
    end
end

# ============================================================================
# EXPORTS
# ============================================================================

export
    CognitiveState,
    cognition_cycle,
    run_cognitive_loop,
    create_cognitive_state,
    reset_cognitive_state!,
    get_cognitive_summary,
    build_learning_experience,
    COGNITIVE_FREQUENCY_HZ,
    CYCLE_DURATION_MS,
    ENERGY_CRITICAL,
    ENERGY_LOW,
    ENERGY_RECOVERY,
    STUCK_CONFIDENCE_THRESHOLD,
    update_stuck_detection!,
    handle_stuck_state,
    try_synthesize_and_execute,
    _SYNTHESIZER_AVAILABLE,
    _SCRIPTMEMORY_AVAILABLE

end # module
