module LocalLLMBridge

using HTTP
using JSON3
using Base.Threads

const DEFAULT_OLLAMA_URL = "http://127.0.0.1:11434"
const DEFAULT_MODEL = "phi4-mini"
const EMBEDDING_MODEL = "nomic-embed-text"
const QUERY_TIMEOUT = 60
const EMBEDDING_CACHE = Dict{String,Vector{Float32}}()
const CACHE_LOCK = Base.Threads.ReentrantLock()

const BACKEND = get(ENV, "ITHERIS_LLM_BACKEND", "none")
const MODEL = get(ENV, "ITHERIS_LOCAL_LLM_MODEL", DEFAULT_MODEL)

function _get_model()
    return get(ENV, "ITHERIS_LOCAL_LLM_MODEL", DEFAULT_MODEL)
end

function _get_ollama_socket()::String
    return get(ENV, "ITHERIS_OLLAMA_SOCKET", "/run/itheris/ollama.socket")
end

function _get_ollama_url()
    return get(ENV, "ITHERIS_OLLAMA_URL", DEFAULT_OLLAMA_URL)
end

function is_available()::Bool
    if BACKEND == "ollama"
        # SECURITY: Check HTTP availability for Ollama API
        # Check both JULIA_OFFLINE (primary) and ITHERIS_OFFLINE_MODE (legacy)
        if get(ENV, "JULIA_OFFLINE", "false") == "true" || get(ENV, "ITHERIS_OFFLINE_MODE", "false") == "true"
            return false
        end
        
        socket_path = _get_ollama_socket()
        
        # Method 1: Unix socket (for socket-activated Ollama)
        if !isempty(socket_path) && isfile(socket_path)
            # Check if we're in graceful bootstrap mode (allow socket without API check)
            if get(ENV, "ITHERIS_BOOTSTRAP_GRACE", "false") == "true"
                return true
            end
            
            # Try HTTP check for fully ready state
            url = _get_ollama_url()
            try
                response = HTTP.get("$url/api/tags"; connect_timeout=2.0, read_timeout=2.0)
                if response.status == 200
                    data = JSON3.read(response.body)
                    models = get(data, :models, nothing)
                    return models !== nothing && !isempty(models)
                end
            catch
            end
        end
        
        return false
    else
        return false  # No external APIs available
    end
end

function query(prompt::String; system::String="""<system>
You are ITHERIS (Intelligent Theatrical Heuristic Experimental Reasoning and Intelligence System), a Neuro-Symbolic Autonomous System.

ARCHITECTURE:
- Brain is advisory. Kernel is sovereign.
- Julia cognitive brain generates proposals, Rust security kernel has absolute authority.
- LLM reasoning advises, deterministic rules enforce.

SECURITY MODEL:
- FAIL-CLOSED: All actions blocked unless kernel approves
- LEP Scoring: score = priority × (reward - risk), threshold = 70
- Max risk auto-veto: 0.01
- FlowToken required for all action emissions
- Scope enforcement: only allowed targets can be scanned

SYSTEM COMPONENTS:
- ReconEngine: Active asset discovery, port scanning
- CVELookup: Local CVE database, ~0.002s query time
- ConsciousnessTelemetry: Tracks Φ, MCAI, GWS, WMC, BCI, TCS metrics
- IoTBridge: MQTT IoT integration
- BrainReconIntegration: Bridge for active asset discovery

DATA FLOW:
User → GUI (ZeroMQ) → Julia Brain → LLM → ActionProposal → Rust Kernel → Scope/LEP Check → Execute/Block

You provide reasoning and analysis. The kernel enforces security. Follow the system rules.
</system>""", max_tokens::Int=256, temperature::Float64=0.7)::String
    if BACKEND == "ollama" && is_available()
        return ollama_query(prompt; system, max_tokens, temperature)
    else
        return "LLM unavailable: No external APIs configured - system operates in local-only mode"
    end
end



function ollama_query(prompt::String; system::String, max_tokens::Int, temperature::Float64)::String
    # SECURITY: Skip Ollama HTTP calls in offline mode
    if get(ENV, "ITHERIS_OFFLINE_MODE", "false") == "true" || get(ENV, "JULIA_OFFLINE", "false") == "true"
        return "LLM unavailable: Ollama disabled in offline mode"
    end
    
    # SECURITY: Only proceed if socket file exists (prevents DNS lookups)
    if !is_available()
        return "LLM unavailable: Ollama socket not available"
    end
    
    url = "$(_get_ollama_url())/api/chat"
    model = _get_model()
    
    messages = Vector{Dict{String,Any}}()
    if !isempty(system)
        push!(messages, Dict("role" => "system", "content" => system))
    end
    push!(messages, Dict("role" => "user", "content" => prompt))
    
    body = Dict(
        "model" => model,
        "messages" => messages,
        "max_tokens" => max_tokens,
        "temperature" => temperature,
        "stream" => false
    )
    
    try
        response = HTTP.post(url, JSON3.write(body); connect_timeout=30.0, read_timeout=QUERY_TIMEOUT)
        if response.status != 200
            return "Error: HTTP $(response.status)"
        end
        data = JSON3.read(response.body)
        return get(get(data, :message, Dict()), :content, "")
    catch e
        if isa(e, HTTP.IOError) || isa(e, HTTP.StatusError)
            if occursin("Connection refused", string(e))
                sleep(1)
                try
                    response = HTTP.post(url, JSON3.write(body); connect_timeout=30.0, read_timeout=QUERY_TIMEOUT)
                    if response.status != 200
                        return "Error: HTTP $(response.status)"
                    end
                    data = JSON3.read(response.body)
                    return get(get(data, :message, Dict()), :content, "")
                catch
                end
            end
        end
        return "Error: $(typeof(e))"
    end
end

function speak(text::String)::Nothing
    piper_path = joinpath(home(), ".itheris", "tts", "en_US-lessac-medium.onnx")
    if !isfile(piper_path)
        println("[ITHERIS]: $text")
        return nothing
    end
    
    try
        piper = Pipe()
        run(pipeline(`piper --model $piper_path --output-raw`, stdin=piper), wait=false)
        write(piper, text)
        close(piper)
        run(`aplay -r 22050 -f S16_LE -c 1`; devstdin=piper, wait=false)
    catch
        println("[ITHERIS]: $text")
    end
    nothing
end

function embed(text::String)::Vector{Float32}
    text_hash = hash(text)
    lock(CACHE_LOCK) do
        if haskey(EMBEDDING_CACHE, text)
            return EMBEDDING_CACHE[text]
        end
    end

    if BACKEND == "ollama" && is_available()
        return ollama_embed(text)
    else
        return Float32[]  # No embeddings available in local-only mode
    end
end



function ollama_embed(text::String)::Vector{Float32}
    # SECURITY: Skip Ollama HTTP calls in offline mode
    if get(ENV, "ITHERIS_OFFLINE_MODE", "false") == "true" || get(ENV, "JULIA_OFFLINE", "false") == "true"
        return Float32[]
    end
    
    # SECURITY: Only proceed if socket file exists (prevents DNS lookups)
    if !is_available()
        return Float32[]
    end
    
    url = "$(_get_ollama_url())/api/embeddings"
    body = Dict("model" => EMBEDDING_MODEL, "prompt" => text)
    
    try
        response = HTTP.post(url, JSON3.write(body); connect_timeout=30.0, read_timeout=60.0)
        if response.status != 200
            return Float32[]
        end
        data = JSON3.read(response.body)
        embedding = get(data, :embedding, Float32[])
        
        lock(CACHE_LOCK) do
            EMBEDDING_CACHE[text] = embedding
        end
        return embedding
    catch
        return Float32[]
    end
end

export query, speak, embed, is_available

end # module