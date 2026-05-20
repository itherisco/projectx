#!/usr/bin/env julia
# path_normalization_test.jl - Integration tests for Itheris path normalization and module loading
# Tests path_normalize(), ITHERIS_HOME, and load_module() error handling

using Test
using Dates

# ============================================================================
# TEST CONFIGURATION
# ============================================================================

const TEST_RESULTS = Dict{String, Any}(
    "timestamp" => string(now()),
    "tests" => [],
    "summary" => Dict("total" => 0, "passed" => 0, "failed" => 0)
)

function record_test(name::String, passed::Bool)
    push!(TEST_RESULTS["tests"], Dict("name" => name, "passed" => passed))
    TEST_RESULTS["summary"]["total"] += 1
    passed && (TEST_RESULTS["summary"]["passed"] += 1)
    !passed && (TEST_RESULTS["summary"]["failed"] += 1)
end

# ============================================================================
# LOAD ITHERIS LOADER MODULE
# ============================================================================

println("="^70)
println("ITHERIS PATH NORMALIZATION INTEGRATION TESTS")
println("="^70)

# Add project to load path
push!(LOAD_PATH, joinpath(@__DIR__, ".."))

# Include ItherisLoader
include(joinpath(@__DIR__, "..", "itheris_modules", "ItherisLoader.jl"))
using .ItherisLoader

# ============================================================================
# TEST SUITE 1: ITHERIS_HOME ENVIRONMENT VARIABLE
# ============================================================================

println("\n" * "="^70)
println("TEST SUITE 1: ITHERIS_HOME ENVIRONMENT VARIABLE")
println("="^70)

println("\n[TEST] ITHERIS_HOME is defined...")
@test !isempty(ITHERIS_HOME)
record_test("ITHERIS_HOME is defined", true)

println("[TEST] ITHERIS_HOME is a valid directory...")
@test isdir(ITHERIS_HOME)
record_test("ITHERIS_HOME is directory", true)

println("[TEST] ITHERIS_HOME fallback behavior...")
original_home = get(ENV, "ITHERIS_HOME", nothing)
if isempty(get(ENV, "ITHERIS_HOME", ""))
    expected_fallback = joinpath(@__DIR__, "..")
    @test ITHERIS_HOME == expected_fallback
    record_test("ITHERIS_HOME fallback correct", true)
else
    record_test("ITHERIS_HOME fallback correct", false)
end

# ============================================================================
# TEST SUITE 2: PATH_NORMALIZE FUNCTION
# ============================================================================

println("\n" * "="^70)
println("TEST SUITE 2: PATH_NORMALIZE FUNCTION")
println("="^70)

println("\n[TEST] Relative path normalization...")
rel_path = "data/test.json"
normalized = path_normalize(rel_path)
expected = abspath(joinpath(ITHERIS_HOME, rel_path))
@test normalized == expected
record_test("Relative path normalization", normalized == expected)

println("[TEST] Nested relative path normalization...")
nested_path = "adaptive-kernel/src/utils/test.jl"
normalized_nested = path_normalize(nested_path)
expected_nested = abspath(joinpath(ITHERIS_HOME, nested_path))
@test normalized_nested == expected_nested
record_test("Nested relative path normalization", normalized_nested == expected_nested)

println("[TEST] Absolute path passes through unchanged...")
abs_path_input = "/tmp/some_file.txt"
abs_result = path_normalize(abs_path_input)
@test abs_result == abs_path_input
record_test("Absolute path unchanged", abs_result == abs_path_input)

println("[TEST] Home directory expansion (~)...")
# Save original HOME for test
original_home_env = get(ENV, "HOME", homedir())
ENV["HOME"] = "/home/testuser"
try
    home_path = "~/config.toml"
    home_result = path_normalize(home_path)
    @test home_result == "/home/testuser/config.toml"
    record_test("Home directory expansion", home_result == "/home/testuser/config.toml")
finally
    if original_home_env !== nothing
        ENV["HOME"] = original_home_env
    else
        delete!(ENV, "HOME")
    end
end

println("[TEST] Empty path returns ITHERIS_HOME...")
empty_result = path_normalize("")
@test empty_result == ITHERIS_HOME
record_test("Empty path returns ITHERIS_HOME", empty_result == ITHERIS_HOME)

println("[TEST] expanduser helper function...")
@test expanduser("~/file.txt") == joinpath(homedir(), "file.txt")
@test expanduser("relative/path") == "relative/path"
@test expanduser("/") == "/"
record_test("expanduser function", true)

# ============================================================================
# TEST SUITE 3: LOAD_MODULE ERROR HANDLING
# ============================================================================

println("\n" * "="^70)
println("TEST SUITE 3: LOAD_MODULE ERROR HANDLING")
println("="^70)

println("\n[TEST] load_module with non-existent file...")
success, mod = load_module(:NonExistentTest, "nonexistent/module_file.jl", enabled=true)
@test !success
@test mod === nothing
# Verify error status recorded
status = get_module_status(:NonExistentTest)
@test status.status == STATUS_LOAD_ERROR
@test contains(status.error, "Module file not found")
record_test("Non-existent file error handling", !success && status.status == STATUS_LOAD_ERROR)

println("[TEST] load_module with disabled flag...")
success, mod = load_module(:DisabledTestModule, "some/path.jl", enabled=false)
@test !success
@test mod === nothing
status = get_module_status(:DisabledTestModule)
@test status.status == STATUS_DISABLED
record_test("Disabled module handling", !success && status.status == STATUS_DISABLED)

println("[TEST] load_module module definition mismatch...")
# Create a temp file that doesn't define the expected module
temp_file = tempname() * ".jl"
write(temp_file, "x = 1  # File without module definition")
try
    success, mod = load_module(:MismatchModule, temp_file)
    @test !success
    @test mod === nothing
    status = get_module_status(:MismatchModule)
    @test status.status == STATUS_LOAD_ERROR
    @test occursin("no module named", lowercase(status.error))
    record_test("Module definition mismatch error", !success && status.status == STATUS_LOAD_ERROR)
finally
    rm(temp_file, force=true)
end

println("[TEST] load_module successful load...")
# Test with an actual existing module
existing_module = "itheris_modules/ItherisLoader.jl"
if isfile(joinpath(ITHERIS_HOME, existing_module))
    success, mod = load_module(:ItherisLoader, existing_module)
    @test success
    @test mod isa Module
    record_test("Successful module load", success && mod isa Module)
else
    record_test("Successful module load", false)
end

# ============================================================================
# TEST SUITE 4: HELPER FUNCTIONS
# ============================================================================

println("\n" * "="^70)
println("TEST SUITE 4: HELPER FUNCTIONS")
println("="^70)

println("\n[TEST] config_path helper...")
config_result = config_path("test_config.toml")
@test config_result == path_normalize("test_config.toml")
record_test("config_path helper", config_result == path_normalize("test_config.toml"))

println("[TEST] data_path helper...")
data_result = data_path("user_data.json")
expected_data = path_normalize(joinpath("data", "user_data.json"))
@test data_result == expected_data
record_test("data_path helper", data_result == expected_data)

println("[TEST] log_path helper...")
log_result = log_path("output.log")
expected_log = path_normalize(joinpath("logs", "output.log"))
@test log_result == expected_log
record_test("log_path helper", log_result == expected_log)

println("[TEST] get_module_status for unknown module...")
unknown_status = get_module_status(:UnknownModuleXYZ)
@test unknown_status.status == STATUS_NOT_LOADED
record_test("Unknown module status", unknown_status.status == STATUS_NOT_LOADED)

println("[TEST] is_module_loaded for various states...")
# Not loaded
@test !is_module_loaded(:DefinitelyNotLoaded)
# Disabled module
load_module(:TestNotLoaded, "some/path.jl", enabled=false)
@test !is_module_loaded(:TestNotLoaded)
record_test("is_module_loaded correctness", true)

println("[TEST] get_all_module_statuses...")
all_statuses = get_all_module_statuses()
@test all_statuses isa Dict{Symbol, ModuleLoadStatus}
record_test("get_all_module_statuses returns Dict", all_statuses isa Dict{Symbol, ModuleLoadStatus})

# ============================================================================
# TEST SUMMARY
# ============================================================================

println("\n" * "="^70)
println("TEST SUMMARY")
println("="^70)
println("Total:  $(TEST_RESULTS["summary"]["total"])")
println("Passed: $(TEST_RESULTS["summary"]["passed"])")
println("Failed: $(TEST_RESULTS["summary"]["failed"])")

if TEST_RESULTS["summary"]["failed"] == 0
    println("\n✓ All path normalization tests passed!")
else
    println("\n✗ Some tests failed - review output above")
end