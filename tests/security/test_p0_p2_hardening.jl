using Test

include("../../adaptive-kernel/cognition/language/LanguageUnderstanding.jl")
include("../../adaptive-kernel/persistence/GoalJournal.jl")
ENV["JARVIS_EVENT_LOG_KEY"] = "test-hardening-key"
include("../../adaptive-kernel/src/Persistence/Persistence.jl")

@testset "P0/P2 hardening regressions" begin
    @testset "LanguageUnderstanding contextualize_response updates context" begin
        ctx = LanguageUnderstanding.GroundingContext()
        original_len = length(ctx.conversation_history)
        response = LanguageUnderstanding.contextualize_response("This is a test response", ctx)
        @test response == "This is a test response"
        @test length(ctx.conversation_history) == original_len + 1
        @test ctx.conversation_history[end][:is_user] == false
    end

    @testset "GoalJournal round-trip persists latest state" begin
        GoalJournal.clear_journal()
        GoalJournal.write_goal_state("hardening_goal", 42.0; status=:active, metadata=Dict("owner" => "test"))
        last_entry = GoalJournal.read_last_goal_state()
        @test last_entry !== nothing
        @test last_entry.state.goal_name == "hardening_goal"
        @test Int(round(last_entry.state.progress_percent)) == 42
    end

    @testset "Persistence hash chain validates append-only events" begin
        tmp_file = tempname() * ".log"
        Persistence.set_event_log_file(tmp_file)
        Persistence.save_event(Dict("type" => "state_dump", "data" => Dict("a" => 1)))
        Persistence.save_audit_event(
            "CONFIRMATION_AUDIT";
            actor="test_runner",
            trust_level="TRUST_LIMITED",
            decision="CONFIRMATION_CONFIRMED",
            details=Dict{String, Any}("proposal_id" => "p1"),
        )
        ok, count = Persistence.verify_event_chain()
        @test ok == true
        @test count >= 2
    end
end
