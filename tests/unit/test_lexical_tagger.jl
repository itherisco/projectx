"""
# test_lexical_tagger.jl

Tests for the Deterministic Lexical Tagger (air-gapped/low-memory variant).
"""

module TestLexicalTagger

using Test

include(joinpath(@__DIR__, "..", "..", "adaptive-kernel", "capabilities", "nlp", "NLPEngine.jl"))

@testset "Lexical Tagger Tests" begin
    @testset "Subnet Extraction" begin
        entities = NLPEngine.lexical_extract_entities("Scan 192.168.1.0/24 for threats")
        subnets = filter(e -> e.label == :ip_subnet, entities)
        @test length(subnets) == 1
        @test subnets[1].value == "192.168.1.0/24"
        @test subnets[1].confidence == 1.0f0
    end

    @testset "CVE Extraction" begin
        entities = NLPEngine.lexical_extract_entities("Check CVE-2024-12345 and CVE-2023-98765")
        cves = filter(e -> e.label == :cve_id, entities)
        @test length(cves) == 2
        @test uppercase(cves[1].value) == "CVE-2024-12345"
        @test uppercase(cves[2].value) == "CVE-2023-98765"
    end

    @testset "Datetime Extraction" begin
        entities = NLPEngine.lexical_extract_entities("Schedule for today and tomorrow at 3PM")
        datetimes = filter(e -> e.label == :datetime, entities)
        @test length(datetimes) >= 2
    end

    @testset "Filepath Extraction" begin
        entities = NLPEngine.lexical_extract_entities("Analyze /home/user/project/main.jl and /var/log/auth.log")
        paths = filter(e -> e.label == :filepath, entities)
        @test length(paths) >= 1
    end

    @testset "Intent Recognition" begin
        @test NLPEngine.lexical_parse_command("scan 10.0.0.1").action == :recon_scan
        @test NLPEngine.lexical_parse_command("analyze /tmp/data").action == :parse_log
        @test NLPEngine.lexical_parse_command("check status").action == :check_status
        @test NLPEngine.lexical_parse_command("schedule meeting").action == :schedule_task
        @test NLPEngine.lexical_parse_command("do nothing").action == :unknown
    end

    @testset "Convenience Functions" begin
        entities = NLPEngine.extract_entities("scan 192.168.1.0")
        @test length(entities) == 1
        @test entities[1].label == :ip_subnet

        parsed = NLPEngine.parse_command("analyze CVE-2024-0001")
        @test parsed.action == :parse_log
        @test length(parsed.entities) == 1
    end

    @testset "Full Command Parsing" begin
        result = NLPEngine.lexical_parse_command("scan 192.168.1.0/24 for CVE-2024-12345 today")
        @test result.action == :recon_scan
        @test length(result.entities) == 3
    end
end

end # module TestLexicalTagger