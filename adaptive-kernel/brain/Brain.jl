"""
# Brain.jl - Sovereign Cognitive Orchestrator
"""
module Brain

using Main.Kernel
using Main.SocketConnector
using Main.VectorMemory
using Main.LocalLLMBridge
using Main.PerceptionStream
using JSON
using Dates

# Security Gate: Strictly block non-local traffic
const ALLOWED_HOSTS = r"^(localhost|127\.0\.0\.1|::1|0\.0\.0\.0)$"

function is_sanctioned_target(target::String)
    # Simple regex block for any non-local domains
    if occursin(r"^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$", target)
        return target == "127.0.0.1"
    end
    return target == "localhost"
end

"""
    process_cycle!(ctx)

Executes the ReAct (Reasoning -> Acting -> Observing) loop.
"""
function process_cycle!(ctx)
    # 1. OBSERVING (Ingest sensory data)
    percepts = PerceptionStream.get_latest_percepts(ctx.sensory_buffer, 5)
    
    # 2. REASONING (Semantic Triage)
    for percept in percepts
        # ReAct: Reason about the percept
        println("[Brain] Reasoning about: $(percept.source)")
        
        # 3. ACTING (Sanctioned Actions Only)
        if percept.source == PerceptionStream.user_text
            msg = percept.payload["text"]
            
            # Security Rule Check
            if occursin(r"http|https|scan|dns", lowercase(msg)) && !occursin(ALLOWED_HOSTS, msg)
                println("[Brain] 🛡️ Security Veto: Action involves non-local network resource. Blocking.")
                continue
            end
            
            # Action: Log to Vector Memory
            VectorMemory.add_memory!(ctx.world_ctx[:memory], msg, rand(Float32, 128))
            println("[Brain] Action: Committed to Sovereign Memory.")
        end
    end
end

export process_cycle!, is_sanctioned_target

end # module
