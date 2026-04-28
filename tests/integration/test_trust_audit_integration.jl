using Test
using SHA

ENV["JARVIS_EVENT_LOG_KEY"] = "test-trust-audit-key"

include("../../adaptive-kernel/kernel/trust/Trust.jl")
using .Trust
include("../../adaptive-kernel/src/Persistence/Persistence.jl")

@testset "Trust to confirmation to audit integration" begin
    tmp_file = tempname() * ".events.log"
    Persistence.set_event_log_file(tmp_file)

    context = Dict{String, Any}(
        "recent_failures" => 2,
        "system_load" => 0.81,
        "actor_trust" => "TRUST_LIMITED",
        "session_age_seconds" => 10,
    )

    risk = Trust.classify_action_risk(
        "proposal-1",
        "execute_shell",
        Dict{String, Any}("path" => "/etc/hosts"),
        context,
    )
    @test Int(risk) >= Int(Trust.MEDIUM)

    gate = Trust.SecureConfirmationGate.ConfirmationGate(
        UInt64(30);
        auto_deny_on_timeout=true,
        secret_key=sha256("integration-test-secret"),
        max_pending=UInt64(16),
    )

    token = Trust.SecureConfirmationGate.require_confirmation(
        gate,
        "proposal-1",
        "execute_shell",
        Dict{String, Any}("command" => "echo test"),
        Trust.SecureConfirmationGate.MEDIUM,
    )
    @test token !== nothing

    confirmed = Trust.SecureConfirmationGate.confirm_action(gate, token)
    @test confirmed == true

    Persistence.save_audit_event(
        "TRUST_CONFIRMATION_DECISION";
        actor="integration_test",
        trust_level="TRUST_LIMITED",
        decision="CONFIRMED",
        details=Dict{String, Any}(
            "proposal_id" => "proposal-1",
            "capability_id" => "execute_shell",
            "risk_level" => string(risk),
            "token_present" => true,
        ),
    )

    ok, count = Persistence.verify_event_chain()
    @test ok == true
    @test count >= 1

    events = Persistence.load_events()
    @test any(e -> get(e, "event_type", "") == "TRUST_CONFIRMATION_DECISION", events)
end
