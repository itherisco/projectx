module ActionEmitter

using ..ConsciousnessTelemetry
using JSON
using ..SharedTypes
using ..Persistence.SqliteJournal
using JSON3
using Dates
using ..kernel.ipc.SocketConnector

# const ACTION_SOCKET = "/home/badra/.itheris/run/itheris_actions.sock"  # No longer used - communication via SocketConnector

export parse_action_proposal, emit_json

"""
    parse_action_proposal(json_string::String)::Union{ActionProposal, Nothing}

Parse a JSON action proposal from LLM output. Returns nothing if parsing fails.
Expected format: {"action": "capability_id", "parameters": {...}, "reasoning": "..."}
or the ActionProposal struct format: {"capability_id": "...", "confidence": 0.9, ...}
"""
function parse_action_proposal(json_string::String)::Union{ActionProposal, Nothing}
    try
        input = strip(json_string)
        
        json_start = findfirst("{", input)
        if json_start === nothing
            return nothing
        end
        
        json_str = input[json_start[1]:end]
        
        depth = 0
        json_end = length(json_str)
        for (i, c) in enumerate(json_str)
            if c == '{'
                depth += 1
            elseif c == '}'
                depth -= 1
                if depth == 0
                    json_end = i
                    break
                end
            end
        end
        
        json_str = json_str[1:json_end]
        
        data = JSON.parse(json_str)
        
        if haskey(data, "capability_id")
            capability_id = get(data, "capability_id", "")
            confidence = get(data, "confidence", 0.5)
            predicted_cost = get(data, "predicted_cost", 0.0)
            predicted_reward = get(data, "predicted_reward", 0.5)
            risk = get(data, "risk", "medium")
            reasoning = get(data, "reasoning", "")
            
            return ActionProposal(
                string(capability_id),
                Float32(confidence),
                Float32(predicted_cost),
                Float32(predicted_reward),
                typeof(risk) == String ? risk : Float32(risk),
                string(reasoning)
            )
        elseif haskey(data, "action")
            capability_id = get(data, "action", "")
            parameters = get(data, "parameters", Dict())
            reasoning = get(data, "reasoning", "")
            confidence = get(data, "confidence", 0.5)
            
            predicted_cost = get(parameters, "cost", get(parameters, "predicted_cost", 0.0))
            predicted_reward = get(parameters, "reward", get(parameters, "predicted_reward", 0.5))
            risk = get(parameters, "risk", "medium")
            
            return ActionProposal(
                string(capability_id),
                Float32(confidence),
                Float32(predicted_cost),
                Float32(predicted_reward),
                typeof(risk) == String ? risk : Float32(risk),
                string(reasoning)
            )
        else
            return nothing
        end
    catch e
        @warn "Failed to parse action proposal: $e"
        return nothing
    end
end

"""
    emit_json(proposal::ActionProposal; speak::Bool=false)::String

Serialize an ActionProposal to JSON string for sending to Rust kernel.
"""
function emit_json(proposal::ActionProposal; speak::Bool=false)::String
    risk_value = get_risk_value(proposal)
    
    payload = Dict(
        "action_type" => "action_proposal",
        "capability_id" => proposal.capability_id,
        "confidence" => Float64(proposal.confidence),
        "predicted_cost" => Float64(proposal.predicted_cost),
        "predicted_reward" => Float64(proposal.predicted_reward),
        "risk" => Float64(risk_value),
        "reasoning" => proposal.reasoning,
        "speak" => speak
    )
    
    return JSON.json(payload)
end

"""
    emit(action_type::String, message::String; speak::Bool=false, flow_token::Union{Dict, Nothing}=nothing)

Sends an action payload to the Rust kernel via a Unix socket.

SECURITY: Mandatory FlowIntegrity token enforcement.
"""
function emit(action_type::String, message::String; speak::Bool=false, flow_token::Union{Dict, Nothing}=nothing)
    att = GLOBAL_ATTENTION[]
    if att !== nothing && !require_attention!(att)
        @warn "No user attention - action blocked: $action_type"
        return
    end
    
    if flow_token === nothing
        @error "🛑 [SECURITY] Attempted to emit action without FlowToken - BLOCKED" action=action_type
        return
    end
    
    payload = Dict(
        "action_type" => action_type,
        "message" => message,
        "speak" => speak,
        "flow_token" => flow_token
    )
    
    try
        # Format payload for Warden SocketConnector
        # Following the pattern: {"intent": "string", "target": "string", "params": object}
        wardenaction = Dict(
            "intent" => action_type,
            "target" => "action_emitter",
            "params" => Dict(
                "message" => message,
                "speak" => speak,
                "flow_token" => flow_token
            )
        )
        
        # Create a temporary SocketState for this operation
        socket_state = SocketConnector.SocketState()
        
        # Send via SocketConnector
        response = SocketConnector.send_action(wardenaction, socket_state)
        
        if get(response, "status", "error") == "sanctioned"
            @info "✅ Action emitted with FlowToken" action=action_type
        else
            @warn "Failed to emit action: $(get(response, "error", "Unknown error"))" action=action_type
        end
        
         # Also persist the action to SQLite journal for long-term memory
         try
             # Determine if this is an action proposal or direct action
             if action_type == "action_proposal"
                 # Parse the message as JSON to extract proposal details
                 proposal_data = JSON.parse(message)
                 capability_id = get(proposal_data, "capability_id", "unknown")
                 confidence = get(proposal_data, "confidence", 0.5)
                 predicted_cost = get(proposal_data, "predicted_cost", 0.0)
                 predicted_reward = get(proposal_data, "predicted_reward", 0.5)
                 risk = get(proposal_data, "risk", "medium")
                 reasoning = get(proposal_data, "reasoning", "")
                 
                 SqliteJournal.write_action(
                     SqliteJournal.init_database(),
                     string(capability_id),
                     Dict(
                         "confidence" => confidence,
                         "predicted_cost" => predicted_cost,
                         "predicted_reward" => predicted_reward
                     ),
                     Dict(
                         "status" => "proposed",
                         "timestamp" => string(Dates.now())
                     ),
                     true,  # Assume proposed actions are approved for persistence
                     string(risk),
                     reasoning
                 )
                 
                 # Also persist as an experience for learning
                 SqliteJournal.write_experience(
                     SqliteJournal.init_database(),
                     "action_proposal_experience",
                     Dict(
                         "capability_id" => capability_id,
                         "confidence" => confidence,
                         "predicted_cost" => predicted_cost,
                         "predicted_reward" => predicted_reward,
                         "reasoning" => reasoning,
                         "action_type" => action_type
                     ),
                     source="action_emitter",
                     tags=["action", "proposal", string(capability_id)],
                     confidence=confidence
                 )
             else
                 # Direct action emission
                 SqliteJournal.write_action(
                     SqliteJournal.init_database(),
                     action_type,
                     Dict(),  # No specific parameters for direct actions
                     Dict(
                         "message" => message,
                         "timestamp" => string(Dates.now())
                     ),
                     true,  # Assume direct actions are approved for persistence
                     "medium",  # Default risk level
                     "Direct action emission via ActionEmitter"
                 )
                 
                 # Also persist as an experience for learning
                 SqliteJournal.write_experience(
                     SqliteJournal.init_database(),
                     "direct_action_experience",
                     Dict(
                         "action_type" => action_type,
                         "message" => message,
                         "timestamp" => string(Dates.now())
                     ),
                     source="action_emitter",
                     tags=["action", "direct", action_type],
                     confidence=0.8  # Default confidence for direct actions
                 )
             end
         catch e
             @warn "[ACTION EMITTER] Failed to persist action/experience to SQLite journal: $e"
         end
    catch e
        @warn "[BRAIN] Failed to emit action to Kernel: $e"
    end
end

end # module