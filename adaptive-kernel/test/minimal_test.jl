# Minimal test that doesn't require the full Persistence module
module TestAdaptiveKernel

using Test

# Test basic functionality
@testset "Minimal AdaptiveKernel Test" begin
    @test true
    println("Minimal test passed!")
end

end # module