using Test, NNlib, Random, Statistics

include("../NanoLLM.jl")

using .NanoLLM: LLMConfig, init_params, forward, cross_entropy_loss, count_params

@testset "NanoLLM" begin
    config = LLMConfig()
    rng = MersenneTwister(42)
    ps = init_params(rng, config)
    
    @test count_params(ps) > 0
    
    token_ids = rand(1:256, config.max_seq_len, 2)
    logits = forward(token_ids, ps, config)
    
    @test size(logits) == (config.vocab_size, config.max_seq_len, 2)
    
    targets = rand(1:256, config.max_seq_len, 2)
    loss = cross_entropy_loss(logits, targets)
    
    @test loss isa Float32
    @test loss > 0
end