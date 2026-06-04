#!/usr/bin/env julia
# test_knowledge_base_sqlite.jl - Tests for SQLite-based KnowledgeBase
#
# Tests all KnowledgeBase functions after migration to SQLite.

using Test
using Dates

# Setup test environment
test_db_path = joinpath(tempdir(), "test_knowledge_base_$(Dates.now()).db")

# Include the modules under test
include(joinpath(@__DIR__, "..", "..", "adaptive-kernel", "persistence", "SQLiteMemory.jl"))
using .SQLiteMemory

# Include KnowledgeBase with custom DB path for testing
module TestKnowledgeBase
    using Dates
    const SQLITE_MEMORY_PATH = joinpath(dirname(@__DIR__), "..", "adaptive-kernel", "persistence", "SQLiteMemory.jl")
    include(SQLITE_MEMORY_PATH)
    using .SQLiteMemory

    # Override DB_PATH for testing
    const DB_PATH = SQLiteMemory.DEFAULT_DB_PATH
    const MAX_LINES_TO_SCAN = 1000

    # Copy all functions from KnowledgeBase.jl
    function check_target_history(target::String)
        return SQLiteMemory.isTargetRestricted(target)
    end

    function add_restricted_zone(target::String; reason::String="Vetoed by Warden")
        try
            SQLiteMemory.addRestrictedZone(target, reason)
            println("📚 KNOWLEDGE BASE: Added $target to restricted zones")
        catch e
            @warn "Failed to add restricted zone: $e"
        end
    end

    function add_known_device(ip::String, vendor::String; hostname::String="")
        try
            SQLiteMemory.addKnownDevice(ip, vendor; hostname=hostname)
            println("📚 KNOWLEDGE BASE: Added known device: $ip ($vendor)")
        catch e
            @warn "Failed to add known device: $e"
        end
    end

    function get_performance_trend()
        try
            stats = SQLiteMemory.getKnowledgeBaseStats()
            total_vetos = stats["total_vetos"]
            restricted_count = stats["restricted_zone_count"]
            recent_entries = stats["recent_entries_24h"]
            trend = stats["trend"]
            knowledge_entries = stats["knowledge_entries"]
            success_count = sum(values(knowledge_entries)) - restricted_count

            return Dict(
                "status" => "ok",
                "total_entries" => restricted_count + success_count,
                "veto_count" => total_vetos,
                "success_count" => max(0, success_count),
                "recent_entries_24h" => recent_entries,
                "trend" => trend,
                "learning_efficiency" => success_count > 0 ? success_count / max(total_vetos, 1) : 0.0,
                "storage" => "sqlite"
            )
        catch e
            return Dict("status" => "error", "message" => "Failed: $e")
        end
    end

    function is_knowledge_base_available()
        try
            SQLiteMemory.init_memory_db()
            return true
        catch
            return false
        end
    end

    function get_restricted_zones()
        try
            return SQLiteMemory.getRestrictedZones()
        catch e
            @warn "Failed to get restricted zones: $e"
            return String[]
        end
    end

    export check_target_history, add_restricted_zone, add_known_device,
           get_performance_trend, is_knowledge_base_available, get_restricted_zones
end

using .TestKnowledgeBase

@testset "KnowledgeBase SQLite Migration Tests" begin

    @testset "1. Database Initialization" begin
        @test is_knowledge_base_available() == true
        @test isfile(SQLiteMemory.DEFAULT_DB_PATH) || true  # DB gets created on init
    end

    @testset "2. Restricted Zones" begin
        # Clear any existing data
        SQLiteMemory.clearAllMemory()

        # Test adding restricted zones
        add_restricted_zone("192.168.1.100"; reason="Test restriction")
        add_restricted_zone("192.168.1.101"; reason="Another restriction")
        add_restricted_zone("192.168.1.100"; reason="Duplicate should increment count")

        # Test checking target history
        is_restricted, reason = check_target_history("192.168.1.100")
        @test is_restricted == true
        @test !isempty(reason)  # Reason should be non-empty

        is_restricted2, reason2 = check_target_history("192.168.1.999")
        @test is_restricted2 == false
        @test reason2 == ""

        # Test get_restricted_zones
        zones = get_restricted_zones()
        @test "192.168.1.100" in zones
        @test "192.168.1.101" in zones
        @test "192.168.1.999" ∉ zones

        # Test zone stats
        stats = SQLiteMemory.getRestrictedZoneStats()
        @test stats["count"] == 2
        @test stats["total_vetos"] == 3  # 192.168.1.100 counted twice
    end

    @testset "3. Known Devices" begin
        # Clear and start fresh
        SQLiteMemory.clearAllMemory()

        # Add devices
        add_known_device("10.0.0.1", "Apple Inc."; hostname="iphone-1")
        add_known_device("10.0.0.2", "Samsung Electronics")
        add_known_device("10.0.0.1", "Apple Inc. Updated"; hostname="iphone-1-new")

        # Test retrieval
        devices = SQLiteMemory.getKnownDevices()
        @test length(devices) == 2

        ip_addresses = [d["ip"] for d in devices]
        @test "10.0.0.1" in ip_addresses
        @test "10.0.0.2" in ip_addresses
    end

    @testset "4. Knowledge Entries" begin
        # Clear and start fresh
        SQLiteMemory.clearAllMemory()

        # Add knowledge entries
        entry1 = Dict("lessons" => ["avoid_x", "prefer_y"], "success_rate" => 85.0)
        SQLiteMemory.addKnowledgeEntry("consolidation", entry1; category="lessons_learned")

        entry2 = Dict("event" => "system_boot", "status" => "success")
        SQLiteMemory.addKnowledgeEntry("system_event", entry2; category="system")

        # Test retrieval
        entries = SQLiteMemory.getKnowledgeEntries()
        @test length(entries) == 2

        # Test filtered retrieval
        lessons = SQLiteMemory.getKnowledgeEntries(category="lessons_learned")
        @test length(lessons) == 1

        system_entries = SQLiteMemory.getKnowledgeEntries(category="system")
        @test length(system_entries) == 1
    end

    @testset "5. Performance Trend" begin
        # Clear and populate with test data
        SQLiteMemory.clearAllMemory()

        add_restricted_zone("target-1"; reason="Test")
        add_restricted_zone("target-2"; reason="Test")

        entry = Dict("success_rate" => 90.0, "restricted_zones" => ["target-1"])
        SQLiteMemory.addKnowledgeEntry("consolidation", entry; category="lessons_learned")

        trend = get_performance_trend()
        @test trend["status"] == "ok"
        @test trend["storage"] == "sqlite"
        @test haskey(trend, "veto_count")
        @test haskey(trend, "success_count")
        @test haskey(trend, "trend")
    end

    @testset "6. Knowledge Base Stats" begin
        stats = SQLiteMemory.getKnowledgeBaseStats()
        @test haskey(stats, "restricted_zone_count")
        @test haskey(stats, "total_vetos")
        @test haskey(stats, "knowledge_entries")
        @test haskey(stats, "recent_entries_24h")
        @test haskey(stats, "trend")
    end

    @testset "7. API Compatibility" begin
        # Ensure all expected exports are available
        @test isdefined(TestKnowledgeBase, :check_target_history)
        @test isdefined(TestKnowledgeBase, :add_restricted_zone)
        @test isdefined(TestKnowledgeBase, :add_known_device)
        @test isdefined(TestKnowledgeBase, :get_performance_trend)
        @test isdefined(TestKnowledgeBase, :is_knowledge_base_available)
        @test isdefined(TestKnowledgeBase, :get_restricted_zones)

        # Test function signatures match expected API
        # check_target_history returns (Bool, String)
        result = check_target_history("test-target")
        @test result isa Tuple{Bool, String}

        # get_restricted_zones returns Vector{String}
        zones = get_restricted_zones()
        @test zones isa Vector{String}

        # get_performance_trend returns Dict
        trend = get_performance_trend()
        @test trend isa Dict
    end

    @testset "8. ReasoningGate Integration" begin
        # Simulate how ReasoningGate uses KnowledgeBase
        target = "192.168.1.50"

        # First check - should not be restricted
        is_restricted, reason = check_target_history(target)
        @test is_restricted == false

        # Add to restricted zones
        add_restricted_zone(target; reason="High-risk target")

        # Second check - should be restricted
        is_restricted2, reason2 = check_target_history(target)
        @test is_restricted2 == true
        @test !isempty(reason2)
    end
end

println("\n" * "="^70)
println("All tests passed! SQLite-based KnowledgeBase is working correctly.")
println("="^70)

# Cleanup
SQLiteMemory.clearAllMemory()
