# Autonomous Organism Runtime - Complete integration with Rust Warden IPC
# Implements the full PERCEPTION→PRESSURE→GOAL→PLAN→ACTION→REWARD→LEARNING loop

module AutonomousOrganism

using UUIDs, Dates, Statistics

# Include and import ITHERISCore for brain operations
include(joinpath(@__DIR__, "..", "brain", "itheris_core", "itheris_core_v2.jl"))
import .ITHERISCore

import ..SocketConnector: SocketState, dispatch_to_warden, IntegrationActionProposal, DOMAIN_ACTION, MultiplexedConnection, Channel

export 
    PlanBuffer, GoalEngineWorkspace,
    create_plan_buffer, compile_plan!, dispatch_capability_to_warden,
    evaluate_multi_channel_outcome, capture_system_telemetry,
    run_autonomous_organism!

# ============================================================================
# ZERO-ALLOCATION WORKSPACE
# ============================================================================

"""
    PlanBuffer - Pre-allocated plan execution buffer
"""
mutable struct PlanBuffer
    action_sequence::Vector{Int}
    current_step::Int
    total_steps::Int
    is_active::Bool
end

function create_plan_buffer(max_steps::Int = 10)
    return PlanBuffer(zeros(Int, max_steps), 1, 0, false)
end

"""
    GoalEngineWorkspace - Pre-allocated workspace for goal operations
"""
mutable struct GoalEngineWorkspace
    gen_buffer::Any
    scheduler::Any
    plan_buffer::PlanBuffer
    reward_buffer::Vector{Float32}
end

function GoalEngineWorkspace()
    return GoalEngineWorkspace(
        nothing,
        nothing,
        create_plan_buffer(),
        zeros(Float32, 4)  # [prediction_accuracy, goal_progress, resource_efficiency, novelty]
    )
end

# ============================================================================
# STATIC GOAL-TO-CAPABILITY MAPPING (Zero-allocation template matching)
# ============================================================================

const GOAL_TEMPLATES = Dict{Int, Vector{Tuple{Int, String}}}()  # goal_id -> [(capability_id, reason)]

function init_goal_templates!()
    GOAL_TEMPLATES[1] = [(11, "inspect_processes"), (12, "restart_service")]  # Reduce CPU
    GOAL_TEMPLATES[2] = [(21, "identify_heavy"), (22, "terminate_process")]   # Reduce Memory
    GOAL_TEMPLATES[3] = [(31, "analyze_disk"), (32, "cleanup_temp")]           # Optimize disk
    GOAL_TEMPLATES[4] = [(41, "scan_processes"), (42, "alert_on_threat")]      # Investigate threats
end

# ============================================================================
# PLAN COMPILER (Allocation-free)
# ============================================================================

function compile_plan!(workspace::GoalEngineWorkspace, chosen_goal_id::Int)
    p_buf = workspace.plan_buffer
    p_buf.current_step = 1
    p_buf.is_active = true

    template = get(GOAL_TEMPLATES, chosen_goal_id, [(11, "default_action")])

    for (i, (cap_id, _)) in enumerate(template)
        if i <= length(p_buf.action_sequence)
            p_buf.action_sequence[i] = cap_id
        end
    end

    p_buf.total_steps = min(length(template), length(p_buf.action_sequence))
end

# ============================================================================
# SYSTEM TELEMETRY CAPTURE (Integration with SocketConnector)
# ============================================================================

function capture_system_telemetry()
    return Dict{String, Any}(
        "cpu_load" => try
            if isfile("/proc/loadavg")
                load_line = split(read("/proc/loadavg", String))
                parse(Float64, load_line[1]) / 4.0  # Normalize by core count
            else
                rand() * 0.5 + 0.2
            end
        catch
            rand() * 0.5 + 0.2
        end,
        "memory_usage" => try
            total = Sys.total_memory()
            free = Sys.free_memory()
            (total - free) / total
        catch
            rand() * 0.4 + 0.3
        end,
        "disk_io" => rand() * 0.3 + 0.1,
        "threats" => String[],
        "timestamp" => time()
    )
end

# ============================================================================
# MULTI-CHANNEL REALITY EVALUATION
# ============================================================================

function evaluate_multi_channel_outcome(
    prediction::Vector{Float32},
    actual_outcome::Dict{String, Any},
    observation::Dict{String, Any}
)
    # Prediction accuracy: 1 - normalized error
    actual_state = get(observation, "actual_state", prediction)
    pred_acc = if prediction == actual_state
        1.0f0
    else
        1.0f0 - mean(abs.(prediction .- actual_state))
    end

    # Goal progress: based on goal completion state
    goal_progress = get(actual_outcome, "goal_completed", 0.0) |> x -> Float32(x)

    # Resource efficiency: CPU and memory improvement
    cpu_before = get(observation, "cpu_load", 0.5)
    cpu_after = get(actual_outcome, "cpu_after", cpu_before)
    efficiency = Float32(1.0 - abs(cpu_after - cpu_before))

    # Novelty: bonus for exploring new states
    novelty = Float32(0.5)  # Base novelty

    # Weighted sum
    reward = 0.4f0 * pred_acc + 0.3f0 * goal_progress + 0.2f0 * efficiency + 0.1f0 * novelty

    return clamp(reward, 0.0f0, 1.0f0)
end

# ============================================================================
# IPC DISPATCH (Rust Warden integration)
# ============================================================================

"""
    generate_lep_token_if_available(capability_id::String, params::Dict{String, Any}) -> Union{LEPTokenData, Nothing}

Generate LEP token if LEPToken module is available in Main scope.
"""
function generate_lep_token_if_available(capability_id::String, params::Dict{String, Any})
    try
        if isdefined(Main, :LEPToken)
            return Main.LEPToken.generate_lep(capability_id, params; risk_level="Low")
        end
    catch e
        @debug "[LEP] Token generation skipped in AutonomousOrganism" error=e
    end
    return nothing
end

"""
    IntegrationActionProposal - Convenience constructor for AutonomousOrganism
    Creates proposal with all required fields for dispatch_to_warden.
"""
function make_integration_proposal(capability_id::String, params::Dict{String, Any}, lep_flow_token::Union{String, Nothing})
    return IntegrationActionProposal(
        capability_id,
        0.7f0,
        0.8f0,
        0.0f0,
        0.5f0,
        0.3f0;
        reasoning = get(params, "reasoning", "Autonomous organism step"),
        domain = DOMAIN_ACTION,
        flow_token = lep_flow_token
    )
end

function dispatch_capability_to_warden(
    capability_id::Int,
    params::Dict{String, Any},
    socket_state::SocketState
)
    # Map integer capability ID to capability name
    capability_map = Dict{Int, String}(
        11 => "observe_cpu",
        12 => "garbage_collect",
        21 => "observe_memory",
        22 => "list_processes",
        31 => "observe_filesystem",
        32 => "optimize_disk",
        41 => "list_processes",
        42 => "observe_network",
        51 => "alert"
    )

    cap_name = get(capability_map, capability_id, "unknown")

    # SECURITY: Generate and verify LEP token before dispatch
    lep_token = generate_lep_token_if_available(cap_name, params)
    flow_token_str = nothing
    if lep_token !== nothing
        if !Main.LEPToken.verify_lep_signature(lep_token)
            @warn "[LEP] Token verification failed - denying action" capability=cap_name
            return Dict("status" => "error", "error" => "LEP token verification failed")
        end
        flow_token_str = Main.LEPToken.serialize_lep(lep_token)
    end

    # Create proposal with LEP token
    proposal = make_integration_proposal(cap_name, params, flow_token_str)

    return dispatch_to_warden(
        MultiplexedConnection(
            socket_state.cached_socket,
            nothing,
            nothing,
            nothing,
            Channel{Bool}(1),
            true,
            noop_sensor_callback
        ),
        proposal
    )
end

# ============================================================================
# LEP Token Helper for Direct Dispatch
# ============================================================================

"""
    dispatch_to_warden_with_lep(conn::MultiplexedConnection, capability_id::String, params::Dict{String, Any})

Direct dispatch helper that includes LEP token automatically.
"""
function dispatch_to_warden_with_lep(conn::MultiplexedConnection, capability_id::String, params::Dict{String, Any})
    lep_token = generate_lep_token_if_available(capability_id, params)
    flow_token_str = nothing
    if lep_token !== nothing
        if !Main.LEPToken.verify_lep_signature(lep_token)
            return Dict("status" => "error", "error" => "LEP token verification failed")
        end
        flow_token_str = Main.LEPToken.serialize_lep(lep_token)
    end

    proposal = make_integration_proposal(capability_id, params, flow_token_str)

    return dispatch_to_warden(conn, proposal)
end

# ============================================================================
# MASTER AUTONOMOUS LOOP
# ============================================================================

function run_autonomous_organism!(brain; socket_state::SocketState=SocketState(), max_cycles::Int=1000)
    # Initialize goal templates once
    init_goal_templates!()

    # Create workspace
    workspace = GoalEngineWorkspace()

    @info "🚀 ITHERIS Autonomous Runtime Active. Sovereign Loop Engaged."

    for cycle in 1:max_cycles
        # 1. PERCEPTION
        obs = capture_system_telemetry()

        # 2. OBSERVE WORLD (pressure detection)
        GoalEngine.observe_world!(brain.pressures, obs)

        # 3. GOAL GENERATION
        if !isempty(brain.pressures.signals)
            GoalEngine.generate_goals!(brain.goal_queue, brain.pressures, cycle, brain.memory.self_mod.drive_weights)
            GoalEngine.schedule_goals!(brain.goal_queue)

            # 4. GOAL SELECTION
            goal = GoalEngine.select_goal!(brain.goal_queue)

            if goal !== nothing
                # 5. PLAN COMPILATION
                compile_plan!(workspace, hash(goal.description) % 10 + 1)

                # 6. EXECUTE PLAN STEPS
                if workspace.plan_buffer.is_active
                    for step in 1:workspace.plan_buffer.total_steps
                        cap_id = workspace.plan_buffer.action_sequence[step]
                        result = dispatch_capability_to_warden(
                            cap_id,
                            Dict("goal_id" => goal.id),
                            socket_state
                        )

                        # 7. REALITY FEEDBACK
                        brain_state = Dict{String, Any}(
                            "prediction" => brain.predictor_buffer,
                            "observation" => ITHERISCore.encode_perception(obs),
                            "goal_target" => goal.description,
                            "drives" => brain.memory.drives,
                            "cpu_load" => obs["cpu_load"],
                            "memory_usage" => obs["memory_usage"]
                        )

                        reward = RealityFeedback.compute_reward(brain_state).total
                        workspace.reward_buffer .= [reward, reward, reward, reward]

                        # 8. LEARNING
                        thought = ITHERISCore.infer(brain, obs)
                        ITHERISCore.learn!(brain, obs, obs, thought, reward, 0.0f0)
                    end

                    # Mark plan complete
                    workspace.plan_buffer.is_active = false
                    GoalEngine.complete_goal!(brain.goal_queue, goal.id)
                end
            end
        end

        # 9. CLEAR PRESSURES
        GoalEngine.clear_pressures!(brain.pressures)

        # 10. Sleep to prevent CPU pinning
        sleep(0.01)
    end
end

# ============================================================================
# Noop sensor callback for MultiplexedConnection construction
# ============================================================================

noop_sensor_callback(_msg) = nothing

end # module AutonomousOrganism