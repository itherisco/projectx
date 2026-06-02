module ChatProtocol

using JSON3, Dates, UUIDs

# Re-export for backward compatibility - alias for parse_inbound
# parse_input is an alias that was used in earlier versions and some
# external integrations. It delegates to parse_inbound for consistency.
export parse_input

@enum InboundType chat_message=0 approval_response=1 ping=2 config_update=3 attention_ping=4 trade_message=5

# Map string to InboundType for parsing
const INBOUND_TYPE_MAP = Dict(
    "chat_message" => chat_message,
    "approval_response" => approval_response,
    "ping" => ping,
    "config_update" => config_update,
    "attention_ping" => attention_ping,
    "trade_message" => trade_message,
    "trade_outcome" => trade_message,
)

struct ChatMessage
    session_id::String
    message_id::String
    type::InboundType
    content::String
    timestamp::DateTime
end

function parse_inbound(raw::Vector{UInt8})::Union{ChatMessage,Nothing}
    try
        d = JSON3.read(String(raw))
        # Get type as string with default
        type_str = haskey(d, :type) ? String(d[:type]) : "chat_message"
        inbound_type = get(INBOUND_TYPE_MAP, type_str, chat_message)
        ChatMessage(
            haskey(d, :session_id) ? String(d[:session_id]) : string(uuid4()),
            haskey(d, :message_id) ? String(d[:message_id]) : string(uuid4()),
            inbound_type,
            haskey(d, :content) ? String(d[:content]) : "",
            now()
        )
    catch e
        @error "Failed to parse inbound message" exception=e raw=String(raw)
        nothing
    end
end

"""
    parse_input(raw::Vector{UInt8}) -> Union{ChatMessage,Nothing}

Alias for parse_inbound for backward compatibility.
Parses raw bytes into a ChatMessage struct.

See also: parse_inbound
"""
parse_input(raw::Vector{UInt8}) = parse_inbound(raw)

"""
    parse_input(raw::AbstractString) -> Union{ChatMessage,Nothing}

Convenience method that accepts a string instead of bytes.
"""
parse_input(raw::AbstractString) = parse_inbound(Vector{UInt8}(codeunits(raw)))

function response_frame(content::String, message_id::String;
                         proposal_id::String="",
                         kernel_decision::String="APPROVED",
                         trust_level::String="TRUST_STANDARD",
                         risk_score::Float32=0f0,
                         confidence::Float32=0.5f0,
                         uncertainty::Float32=0.5f0,
                         fallback_used::Bool=false,
                         fallback_reason::String="",
                         retrieved_at::String=string(now()),
                         sources::Vector{Dict{String, String}}=Dict{String, String}[])
    JSON3.write(Dict(
        :type           => "response",
        :message_id     => message_id,
        :content        => content,
        :proposal_id    => proposal_id,
        :kernel_decision => kernel_decision,
        :trust_level    => trust_level,
        :risk_score     => risk_score,
        :confidence     => clamp(confidence, 0.0f0, 1.0f0),
        :uncertainty    => clamp(uncertainty, 0.0f0, 1.0f0),
        :fallback_used  => fallback_used,
        :fallback_reason => fallback_reason,
        :retrieved_at   => retrieved_at,
        :sources        => sources,
        :timestamp      => string(now()),
    ))
end

function approval_request_frame(proposal_id::String, action::String,
                                  description::String, risk_score::Float32,
                                  capabilities::Vector{String})
    JSON3.write(Dict(
        :type         => "approval_request",
        :proposal_id  => proposal_id,
        :action       => action,
        :description  => description,
        :risk_score   => risk_score,
        :capabilities => capabilities,
        :timestamp    => string(now()),
    ))
end

function metrics_frame(metrics::NamedTuple)
    JSON3.write(Dict(
        :type         => "metrics",
        :phi          => metrics.phi,
        :mcai         => metrics.mcai,
        :gws          => metrics.gws,
        :wmc          => metrics.wmc,
        :bci          => metrics.bci,
        :tcs          => metrics.tcs,
        :trust_level  => metrics.trust_level,
        :cycle_count  => metrics.cycle_count,
        :alert_level  => metrics.alert_level,
        :timestamp    => string(now()),
    ))
end

function error_frame(message_id::String, error::String)
    JSON3.write(Dict(
        :type       => "error",
        :message_id => message_id,
        :error      => error,
        :timestamp  => string(now()),
    ))
end

end
