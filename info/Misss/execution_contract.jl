using UUIDs, Dates

struct ExecutionRequest
    request_id::UUID
    action::String
    parameters::Dict{String,Any}
    risk_level::Symbol  # :low | :medium | :high
    requires_override::Bool
    timestamp::DateTime
end
