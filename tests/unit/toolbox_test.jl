using Test

# Add the adaptive-kernel directory to the load path
push!(LOAD_PATH, "./adaptive-kernel/cognition")

using Toolbox

@testset "Toolbox.jl" begin
    # Test listing capabilities
    capabilities = Toolbox.list_capabilities()
    @test length(capabilities) > 0
    @test "cybersecurity_recon" in capabilities
    @test "system_info" in capabilities
    @test "file_operations" in capabilities
    
    # Test cybersecurity reconnaissance
    result = Toolbox.execute_capability("cybersecurity_recon", Dict("type" => "basic", "target" => "localhost"))
    @test result["status"] == "success"
    @test haskey(result["result"], "open_ports")
    @test haskey(result["result"], "services")
    
    # Test system info
    result = Toolbox.execute_capability("system_info", Dict())
    @test result["status"] == "success"
    @test haskey(result["result"], "hostname")
    @test haskey(result["result"], "memory_total")
    
    # Test file operations - list current directory
    result = Toolbox.execute_capability("file_operations", Dict("operation" => "list", "path" => "."))
    @test result["status"] == "success"
    @test haskey(result["result"], "files")
    
    # Test unknown capability
    result = Toolbox.execute_capability("unknown_capability", Dict())
    @test result["status"] == "error"
    
    println("All Toolbox tests passed!")
end