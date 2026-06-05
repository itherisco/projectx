module RealityFeedback

using Statistics

export evaluate_outcome, compute_reward, RewardComponents, RewardMetrics

struct RewardComponents
    prediction_accuracy::Float32
    goal_progress::Float32
    resource_efficiency::Float32
    novelty::Float32
end

RewardComponents() = RewardComponents(0.25f0, 0.25f0, 0.25f0, 0.25f0)

struct RewardMetrics
    total::Float32
    components::RewardComponents
    raw_metrics::Dict{String, Float32}
end

RewardMetrics() = RewardMetrics(0.0f0, RewardComponents(), Dict{String, Float32}())

function evaluate_outcome(prediction::Vector{Float32}, observation::Vector{Float32})
    prediction_accuracy = evaluate_prediction_accuracy(prediction, observation)
    return prediction_accuracy
end

function evaluate_prediction_accuracy(prediction::Vector{Float32}, observation::Vector{Float32})
    error = mean(abs.(prediction .- observation))
    return 1.0f0 - clamp(error, 0.0f0, 1.0f0)
end

function compute_reward(components::RewardComponents, raw_values::Dict{String, Float32})
    prediction_accuracy = clamp(get(raw_values, "prediction_accuracy", 0.0f0), 0.0f0, 1.0f0)
    goal_progress = clamp(get(raw_values, "goal_progress", 0.0f0), 0.0f0, 1.0f0)
    resource_efficiency = clamp(get(raw_values, "resource_efficiency", 0.0f0), 0.0f0, 1.0f0)
    novelty = clamp(get(raw_values, "novelty", 0.0f0), 0.0f0, 1.0f0)

    total = components.prediction_accuracy * prediction_accuracy +
            components.goal_progress * goal_progress +
            components.resource_efficiency * resource_efficiency +
            components.novelty * novelty

    return RewardMetrics(
        total,
        components,
        Dict(
            "prediction_accuracy" => prediction_accuracy,
            "goal_progress" => goal_progress,
            "resource_efficiency" => resource_efficiency,
            "novelty" => novelty
        )
    )
end

function compute_reward(brain_state::Dict{String, Any}; weights::RewardComponents = RewardComponents())
    raw_values = Dict{String, Float32}()

    prediction = get(brain_state, "prediction", Float32[])
    observation = get(brain_state, "observation", Float32[])
    goal_target = get(brain_state, "goal_target", nothing)

    if !isempty(prediction) && !isempty(observation)
        raw_values["prediction_accuracy"] = evaluate_prediction_accuracy(prediction, observation)
    end

    if goal_target !== nothing
        raw_values["goal_progress"] = compute_goal_progress(brain_state, goal_target)
    end

    raw_values["resource_efficiency"] = compute_resource_efficiency(brain_state)
    raw_values["novelty"] = compute_novelty(brain_state)

    return compute_reward(weights, raw_values)
end

function compute_goal_progress(brain_state::Dict{String, Any}, goal_target::String)
    obsessions = get(brain_state, "obsessions", [])
    if isempty(obsessions)
        return 0.0f0
    end

    total_intensity = sum(o.intensity for o in obsessions if o.target == goal_target)
    return clamp(Float32(total_intensity), 0.0f0, 1.0f0)
end

function compute_resource_efficiency(brain_state::Dict{String, Any})
    cpu = get(brain_state, "cpu_load", 0.5)
    mem = get(brain_state, "memory_usage", 0.5)
    efficiency = clamp(1.0f0 - Float32((cpu + mem) / 2), 0.0f0, 1.0f0)
    return efficiency
end

function compute_novelty(brain_state::Dict{String, Any})
    drives = get(brain_state, "drives", Dict{String, Float32}())
    curiosity = get(drives, "curiosity", 0.0f0)
    creativity = get(drives, "creativity", 0.0f0)
    return clamp(0.5f0 * curiosity + 0.5f0 * creativity, 0.0f0, 1.0f0)
end

end # module RealityFeedback