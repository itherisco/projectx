module ExperienceParser

using JSON

export process_sandbox_feedback, Experience

"""
The structured representation of a real-world consequence.
"""
struct Experience
    exit_code::Int
    stdout::String
    stderr::String
    tensor::Vector{Float32} 
    affective_shift::Dict{String, Float32} 
end

"""
Converts raw Rust sandbox telemetry into a mathematical Experience vector.
"""
function process_sandbox_feedback(raw_json_payload::String, expected_tensor_size::Int=10)::Experience
    # 1. Decode the IPC payload
    data = JSON.parse(raw_json_payload)
    
    exit_code = get(data, "exit_code", -1)
    stdout_text = get(data, "stdout", "")
    stderr_text = get(data, "stderr", "")
    
    # 2. Cognitive Mapping: Convert text to mathematical signals
    # We map structural properties of the shell output to normalized floats.
    tensor = Float32[
        exit_code == 0 ? 1.0f0 : -1.0f0,                 # Binary success/failure
        min(length(stdout_text) / 5000.0f0, 1.0f0),      # Verbosity cap
        min(length(stderr_text) / 1000.0f0, 1.0f0),      # Error severity
        occursin(r"error|failed|command not found"i, stderr_text) ? 1.0f0 : 0.0f0,
        occursin(r"denied|permission"i, stderr_text) ? 1.0f0 : 0.0f0, # Sandbox bounds hit
        length(stdout_text) == 0 && exit_code == 0 ? 1.0f0 : 0.0f0    # Silent success flag
    ]
    
    # Pad the tensor with zeros to perfectly match the Brain's input_size requirement
    while length(tensor) < expected_tensor_size
        push!(tensor, 0.0f0)
    end
    
    # Trim if we somehow overshot the size
    tensor = tensor[1:expected_tensor_size]

    # 3. Affective Shift Calculation
    # How this action changes the system's mood/drives
    affective_shift = Dict{String, Float32}()
    if exit_code == 0
        affective_shift["valence"] = 0.1f0      # Positive reaction
        affective_shift["confidence"] = 0.15f0  # Ego boost
        affective_shift["arousal"] = -0.05f0    # Calming down (task complete)
        affective_shift["curiosity"] = 0.05f0   # Success breeds further exploration
    else
        affective_shift["valence"] = -0.2f0     # Negative reaction
        affective_shift["confidence"] = -0.1f0  # Self-doubt
        affective_shift["arousal"] = 0.3f0      # Highly stimulated / Frustrated
        affective_shift["curiosity"] = -0.1f0   # Retreating from the failed vector
    end

    @info "[SENSORY] Sandbox telemetry parsed into Experience vector." exit_code text_yield=length(stdout_text)
    
    return Experience(exit_code, stdout_text, stderr_text, tensor, affective_shift)
end

end # Module