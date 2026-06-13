"""
# test_context_resolver.jl

Tests for the ContextResolver module.
"""

module TestContextResolver

using Test

include(joinpath(@__DIR__, "..", "..", "adaptive-kernel", "capabilities", "nlp", "NLPEngine.jl"))
include(joinpath(@__DIR__, "..", "..", "adaptive-kernel", "capabilities", "nlp", "ContextResolver.jl"))

using .NLPEngine
using .ContextResolver

@testset "ContextResolver Tests" begin
    @testset "has_entity_type" begin
        intent_with_entity = ParsedIntent(:recon_scan, [LexicalEntity(:ip_subnet, "10.0.0.1", 1.0f0)], "test")
        intent_empty = ParsedIntent(:recon_scan, LexicalEntity[], "test")
        
        @test has_entity_type(intent_with_entity, :ip_subnet)
        @test !has_entity_type(intent_empty, :ip_subnet)
        @test has_entity_type(ParsedIntent(:parse_log, [LexicalEntity(:filepath, "/home/file.jl", 1.0f0)], "test"), :filepath)
    end

    @testset "resolve_intent_context - missing entities escalates" begin
        intent = ParsedIntent(:recon_scan, LexicalEntity[], "scan the target")
        result = resolve_intent_context(intent, "/nonexistent/path.db")
        @test result.action == :request_clarification
    end

    @testset "resolve_intent_context - no required entities for check_status" begin
        intent = ParsedIntent(:check_status, LexicalEntity[], "check status")
        result = resolve_intent_context(intent, "/nonexistent/path.db")
        @test result.action == :check_status
    end

    @testset "fetch_latest_entity_from_memory - handles missing DB" begin
        result = fetch_latest_entity_from_memory("/nonexistent/path.db", :ip_subnet)
        @test result === nothing
    end

    @testset "resolve_intent_context - complete intent unchanged" begin
        intent = ParsedIntent(:check_status, LexicalEntity[], "check status")
        result = resolve_intent_context(intent, "/nonexistent/path.db")
        @test result.action == :check_status
        @test result.entities == intent.entities
    end
end

end # module TestContextResolver