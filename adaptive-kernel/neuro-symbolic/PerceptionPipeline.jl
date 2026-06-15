# PerceptionPipeline module - standalone version (Perception struct from CognitiveRuntime)
# NOTE: Perception struct is defined in CognitiveRuntime.jl - imported via using statement

module PerceptionPipeline

using Dates
using Statistics
using LinearAlgebra

"""
    PerceptualProcessor - Manages all sensory input streams with cross-modal fusion
"""
mutable struct PerceptualProcessor
    visual_salience::Float32
    audio_salience::Float32
    text_salience::Float32
    system_salience::Float32
    buffer_size::Int
    cycle_count::Int
end

PerceptualProcessor() = PerceptualProcessor(0.25f0, 0.25f0, 0.25f0, 0.25f0, 1000, 0)

"""
    VisualFeatures - Processed visual input
"""
struct VisualFeatures
    raw::Vector{Float32}
    salience_score::Float32
    objects_detected::Int
    timestamp::DateTime
end

"""
    VisualFeatures - Processed visual input
"""
struct VisualFeatures
    raw::Vector{Float32}
    salience_score::Float32
    objects_detected::Int
    timestamp::DateTime
end

"""
    AudioFeatures - Processed audio input
"""
struct AudioFeatures
    features::Vector{Float32}
    energy::Float32
    timestamp::DateTime
end

"""
    TextFeatures - Processed text input
"""
struct TextFeatures
    embedding::Vector{Float32}
    sentiment::Float32
    intent::Symbol
    length::Int
    timestamp::DateTime
end

"""
    SystemTelemetry - System state measurements
"""
struct SystemTelemetry
    cpu_load::Float32
    memory_usage::Float32
    disk_io::Float32
    network_latency::Float32
    uptime_hours::Float32
end

"""
    process_system_telemetry(processor::PerceptualProcessor, 
                              telemetry::SystemTelemetry)::Vector{Float32}

Extract and normalize system features into perception vector.
"""
function process_system_telemetry(processor::PerceptualProcessor, 
                                   telemetry::SystemTelemetry)::Vector{Float32}
    return Float32[
        telemetry.cpu_load,
        telemetry.memory_usage,
        telemetry.disk_io,
        telemetry.network_latency,
        # Derived features
        telemetry.cpu_load * 0.5f0 + telemetry.memory_usage * 0.5f0,  # overall_severity
        telemetry.cpu_load > 0.8f0 ? 1.0f0 : 0.0f0,               # threats
        0.5f0,  # file_count placeholder
        0.5f0,  # process_count placeholder
        1.0f0 - max(telemetry.cpu_load, telemetry.memory_usage),      # energy
        0.8f0,  # confidence placeholder
        telemetry.uptime_hours / 168.0f0,  # normalize to days
        0.5f0   # user_activity placeholder
    ]
end

"""
    compute_visual_salience(previous::Vector{Float32}, current::Vector{Float32})::Float32

Detect visual novelty based on feature deviation.
Uses simple statistical measure for efficiency.
"""
function compute_visual_salience(previous::Vector{Float32}, current::Vector{Float32})::Float32
    if length(previous) == 0 || length(current) == 0
        return 0.5f0
    end
    
    # Compute Euclidean distance in feature space
    min_len = min(length(previous), length(current))
    deviation = norm(current[1:min_len] .- previous[1:min_len])
    
    # Normalize to [0,1] with threshold
    salience = Float32(clamp(deviation / 10.0f0, 0.0f0, 1.0f0))
    return salience
end

"""
    compute_audio_salience(energy::Float32, previous_energy::Float32)::Float32

Audio salience based on energy change.
"""
function compute_audio_salience(energy::Float32, previous_energy::Float32)::Float32
    energy_delta = abs(energy - previous_energy)
    return Float32(clamp(energy_delta * 2.0f0, 0.0f0, 1.0f0))
end

"""
    fuse_modalities(processor::PerceptualProcessor, 
                    visual::VisualFeatures, 
                    audio::AudioFeatures, 
                    text::TextFeatures,
                    system::SystemTelemetry)::Perception

Combine all modalities into unified 12D perception (matching existing structure).
"""
function fuse_modalities(processor::PerceptualProcessor, 
                        visual::VisualFeatures, 
                        audio::AudioFeatures, 
                        text::TextFeatures,
                        system::SystemTelemetry)::Perception
    # Use existing Perception struct from CognitiveRuntime
    # For now, compute weighted combination
    
    # Normalize weights based on salience
    total_salience = visual.salience_score + audio.energy + text.sentiment + 0.5f0
    if total_salience > 0
        w_vis = visual.salience_score / total_salience
        w_aud = audio.energy / total_salience
        w_txt = text.sentiment / total_salience
        w_sys = 0.5f0 / total_salience
    else
        w_vis, w_aud, w_txt, w_sys = 0.25f0, 0.25f0, 0.25f0, 0.25f0
    end
    
    return Perception(
        cpu_load = system.cpu_load,
        memory_usage = system.memory_usage,
        disk_io = system.disk_io,
        network_latency = system.network_latency,
        overall_severity = system.cpu_load * 0.5f0 + system.memory_usage * 0.5f0,
        threats = system.cpu_load > 0.8f0 ? 1.0f0 : 0.0f0,
        file_count = 100,
        process_count = 100,
        energy_level = 1.0f0 - max(system.cpu_load, system.memory_usage),
        confidence = 0.8f0,
        system_uptime_hours = system.uptime_hours,
        user_activity_level = min(text.length / 100.0f0, 1.0f0),
        goal_context = zeros(Float32, 8),
        recent_rewards = zeros(Float32, 10),
        time_budget_ms = 100.0f0,
        phi = 0.45f0,
        mcai = 0.7f0,
        cascade_ema = 0.0f0,
        cascade_count = Int32(0),
        cascade_peak = 0.0f0,
        confidence_delta = 0.0f0,
        reward_delta = 0.0f0,
        cumulative_surprise = 0.0f0,
        evolution_cycle_counter = Int32(0),
        evolution_pulse_modulo = Int32(60),
        evolution_debt = 0.0f0,
        evolution_debt_cap = 10.0f0,
        proactive_budget = 0.3f0,
        last_proactive_check = now() - Day(1),
        proactive_cycle_counter = Int32(0),
        proactive_pulse_modulo = Int32(30)
    )
end

"""
    PerceptualSnapshot - Unified snapshot of all sensory inputs
"""
struct PerceptualSnapshot
    visual::VisualFeatures
    audio::AudioFeatures
    text::TextFeatures
    system::SystemTelemetry
    fused_perception::Perception
    timestamp::DateTime
end

export PerceptualProcessor, VisualFeatures, AudioFeatures, TextFeatures, SystemTelemetry
export PerceptualSnapshot, process_system_telemetry, compute_visual_salience
export compute_audio_salience, fuse_modalities

end # module PerceptionPipeline