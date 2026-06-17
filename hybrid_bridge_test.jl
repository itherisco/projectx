# Quick test for Hybrid Bridge Strategy
# Tests Ollama availability and SuperNano fallback

using JSON
using HTTP

const DEFAULT_OLLAMA_URL = "http://127.0.0.1:11434"

function test_ollama()
    println("Testing Ollama connectivity...")
    
    # Check API
    try
        response = HTTP.get("$DEFAULT_OLLAMA_URL/api/tags"; connect_timeout=3.0, read_timeout=3.0)
        if response.status == 200
            data = JSON.parse(String(response.body))
            models = get(data, "models", [])
            println("✅ Ollama API available, models: $(length(models))")
            for m in models
                println("  - $(get(m, "name", "unknown"))")
            end
            return true
        end
    catch e
        println("❌ Ollama API unavailable: $e")
    end
    
    return false
end

function test_supernano()
    println("\nTesting SuperNano initialization...")
    
    try
        include("julia llm/SuperNano/SuperNano.jl")
        using .SuperNano
        
        config = SuperNano.SuperNanoConfig(
            vocab_size = 32000,
            embed_dim = 256,
            num_layers = 6,
            num_heads = 8,
        )
        
        rng = Random.MersenneTwister(42)
        params = SuperNano.init_params(rng, config)
        
        # Load NLP weights
        include("adaptive-kernel/src/CognitiveRuntime.jl")
        # This would normally be called from _init_supernano!
        
        println("✅ SuperNano initialized ($(round(SuperNano.count_params(config)/1e6, digits=2))M params)")
        return true
    catch e
        println("❌ SuperNano failed: $e")
    end
    
    return false
end

# Run tests
ollama_ok = test_ollama()
supernano_ok = test_supernano()

println("\n=== Bridge Status ===")
println("Ollama: $(ollama_ok ? "PRIMARY" : "UNAVAILABLE")")
println("SuperNano: $(supernano_ok ? "FALLBACK READY" : "UNAVAILABLE")")