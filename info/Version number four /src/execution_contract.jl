using UUIDs, Dates, JSON

struct ExecutionRequest
    request_id::UUID
    action::String
    parameters::Dict{String,Any}
    risk_level::Symbol  # :low | :medium | :high
    requires_override::Bool
    timestamp::DateTime
end

struct AuditRecord
    request_id::UUID
    decision::Symbol  # :ALLOW | :DENY
    reason::String
    timestamp::DateTime
end

function JSON.lower(ar::AuditRecord)
    return Dict(
        "request_id" => string(ar.request_id),
        "decision" => string(ar.decision),
        "reason" => ar.reason,
        "timestamp" => string(ar.timestamp)
    )
end
