#!/usr/bin/env julia
# sustained_generation_test.jl - Test SuperNano generation with high token counts

# Activate project environment if needed
if isfile("Project.toml")
    using Pkg
    Pkg.activate(".")
end

println("="^70)
println("SuperNano Sustained Autoregressive Stress Test")
println("="^70)

# Include SuperNano directly
supernano_path = "/home/badra/Documents/alpha/projectx/julia llm/SuperNano/SuperNano.jl"
println("Loading SuperNano from: $supernano_path")
include(supernano_path)
using .SuperNano  # Import the module

using Random
using Dates
using LinearAlgebra

println("SuperNano loaded successfully!")

# Hardware detection and configuration
println("\n[1] Detecting hardware and configuring model...")
hw = SuperNano.detect_hardware()
println("   Detected hardware: $hw")
config = SuperNano.adaptive_config(hw)
println("   Model config: $config")

# Initialize model with random weights (for testing memory safety, not quality)
println("\n[2] Initializing model with random weights...")
rng = Random.MersenneTwister(42)
params = SuperNano.init_params(rng, config)
println("   Model initialized with $(SuperNano.count_params(config)/1e6)M parameters")

# Test prompts of varying complexity
test_prompts = [
    "Hello, how are you?",
    "The quick brown fox jumps over the lazy dog.",
    "In a hole in the ground there lived a hobbit.",
    "To be or not to be, that is the question:",
    "Once upon a midnight dreary, while I pondered, weak and weary,"
]

# Test different token counts: 64, 128, 256, 512
token_counts = [64, 128, 256, 512]

println("\n[3] Running sustained generation tests...")
println("   Testing token counts: $(join(string.(token_counts), ", "))")

for (prompt_idx, prompt) in enumerate(test_prompts)
    println("\n   Test prompt $(prompt_idx): \"$(prompt)\"")
    
    for max_tokens in token_counts
        println("\n     → Generating $(max_tokens) tokens...")
        
        # Time the generation
        start_time = time_ns()
        
        # Force garbage collection before test to get clean baseline
        Base.GC.gc()
        start_gc_time = Base.GC.time()
        
        try
            result = SuperNano.generate_with_tokenizer(
                params, 
                config, 
                nothing,  # Use byte-level fallback tokenizer
                prompt; 
                max_tokens=max_tokens,
                temperature=0.8f0
            )
            
            end_time = time_ns()
            end_gc_time = Base.GC.time()
            
            generation_time_ms = (end_time - start_time) / 1e6
            gc_time_ms = (end_gc_time - start_gc_time) * 1000  # Convert to ms
            
            println("       ✓ Success! Generated $(length(result)) characters")
            println("       ⏱  Time: $(round(generation_time_ms, digits=1)) ms")
            println("       🗑  GC time: $(round(gc_time_ms, digits=1)) ms")
            
            # Show first 100 chars of result for verification
            if length(result) > 100
                println("       📝 Preview: \"$(result[1:100])...\"")
            else
                println("       📝 Result: \"$(result)\"")
            end
            
        catch e
            println("       ✗ ERROR: $(e)")
            println("       Exception type: $(typeof(e))")
            # Continue with next test rather than stopping
            continue
        end
    end
end

println("\n[4] Testing KV-cache performance with long context...")
# Test the generate_cached function directly for better performance measurement
try
    prompt = "The future of artificial intelligence"
    max_tokens = 512
    
    println("   Testing KV-cache with $(max_tokens) token generation...")
    
    # Tokenize prompt (byte-level fallback)
    bytes = codeunits(prompt)
    tokens = Int[min(Int(b), config.vocab_size - 1) for b in bytes]
    pushfirst!(tokens, 2)  # BOS token
    
    start_time = time_ns()
    Base.GC.gc()
    start_gc_time = Base.GC.time()
    
    output_tokens = SuperNano.generate_cached(
        params, 
        config, 
        tokens;
        max_tokens=max_tokens,
        temperature=0.8f0
    )
    
    end_time = time_ns()
    end_gc_time = Base.GC.time()
    
    generation_time_ms = (end_time - start_time) / 1e6
    gc_time_ms = (end_gc_time - start_gc_time) * 1000  # Convert to ms
    
    println("   ✓ KV-cache generation successful!")
    println("   ⏱  Time: $(round(generation_time_ms, digits=1)) ms")
    println("   🗑  GC time: $(round(gc_time_ms, digits=1)) ms")
    println("   🔢 Tokens generated: $(length(output_tokens) - length(tokens))")
    
catch e
    println("   ✗ KV-cache test failed: $(e)")
    println("   Exception type: $(typeof(e))")
end

println("\n[5] Memory fragmentation test - multiple generation cycles...")
println("   Running 5 generation cycles to check for memory leaks...")

for cycle in 1:5
    println("   Cycle $(cycle)/5...")
    Base.GC.gc()
    
    start_time = time_ns()
    start_gc_time = Base.GC.time()
    
    try
        result = SuperNano.generate_with_tokenizer(
            params,
            config,
            nothing,
            "Test cycle $(cycle): ";
            max_tokens=128,
            temperature=0.7f0
        )
        
        end_time = time_ns()
        end_gc_time = Base.GC.time()
        
        gen_time = (end_time - start_time) / 1e6
        gc_time = (end_gc_time - start_gc_time) * 1000  # Convert to ms
        
        println("     ✓ Cycle $(cycle): $(round(gen_time, digits=1)) ms, GC time: $(round(gc_time, digits=1)) ms")
    catch e
        println("     ✗ Cycle $(cycle) failed: $(e)")
    end
    
    # Small delay between cycles
    sleep(0.1)
end

println("\n" * "^"^70)
println("Sustained autoregressive stress test completed!")
println("Monitor GC time to ensure efficient cleanup without stalling.")
println("^"^70)

# Final garbage collection and cleanup
Base.GC.gc()
println("\nFinal cleanup completed.")