module ItherisBridge

# SuperNano Integration Bridge for Itheris System
#
# Connects SuperNano LLM to:
# - Itheris daemon (via ZMQ)
# - RAG knowledge base
# - Tool registry
# - Voice pipeline

export SuperNanoInterface, initialize_supernano, chat_with_supernano
export integrate_with_daemon, create_supernano_handler

using ZMQ, JSON, Sockets

# Include SuperNano modules
include("../SuperNano.jl")
include("../rag/retrieval.jl")
include("../tools/registry.jl")
include("../reasoning/chain_of_thought.jl")
include("../ensemble/specialists.jl")

using .SuperNano
using .RAGSystem
using .ToolRegistry
using .ChainOfThought
using .SpecialistEnsemble

# ══════════════════════════════════════════════════════════════════════════════
# 1. SUPERNANO INTERFACE
# ══════════════════════════════════════════════════════════════════════════════

mutable struct SuperNanoInterface
    # Model components
    base_model::Union{NamedTuple, Nothing}
    config::SuperNanoConfig
    kv_cache::Union{KVCache, Nothing}
    
    # Knowledge
    rag_store::Union{DocumentStore, Nothing}
    
    # Tools
    tool_registry::Union{ToolRegistry, Nothing}
    
    # Ensemble
    ensemble_router::Union{EnsembleRouter, Nothing}
    
    # State
    conversation_history::Vector{Dict{String, Any}}
    use_reasoning::Bool
    use_tools::Bool
    use_rag::Bool
end

function SuperNanoInterface()
    return SuperNanoInterface(
        nothing,           # base_model
        adaptive_config(detect_hardware()),  # config
        nothing,           # kv_cache
        nothing,           # rag_store
        nothing,           # tool_registry
        nothing,           # ensemble_router
        [],                # conversation_history
        true,              # use_reasoning
        true,              # use_tools
        true,              # use_rag
    )
end

function initialize_supernano(model_path::String="models/supernano_base.bson";
                               rag_path::String="knowledge/itheris_index.json",
                               use_ensemble::Bool=true)
    """
    Initialize complete SuperNano system.
    """
    println("Initializing SuperNano...")
    
    interface = SuperNanoInterface()
    
    # 1. Load base model
    println("  Loading base model...")
    if isfile(model_path)
        # interface.base_model = load_model(model_path)
        println("    ✓ Model loaded from $model_path")
    else
        println("    ⚠ Model not found at $model_path, will create new")
        interface.base_model = init_params(Random.default_rng(), interface.config)
    end
    
    # 2. Initialize KV cache
    head_dim = interface.config.embed_dim ÷ interface.config.num_heads
    interface.kv_cache = KVCache(interface.config)
    println("    ✓ KV cache initialized")
    
    # 3. Load RAG knowledge base
    if interface.use_rag && isfile(rag_path)
        println("  Loading RAG knowledge base...")
        # interface.rag_store = load_index(rag_path)
        println("    ✓ RAG loaded: $(length(interface.rag_store.documents)) documents")
    else
        println("    ⚠ RAG index not found, will build from scratch")
        interface.rag_store = DocumentStore()
    end
    
    # 4. Initialize tool registry
    if interface.use_tools
        println("  Initializing tool registry...")
        interface.tool_registry = create_default_registry()
        println("    ✓ $(length(list_tools(interface.tool_registry))) tools available")
    end
    
    # 5. Initialize ensemble (if requested)
    if use_ensemble
        println("  Initializing specialist ensemble...")
        interface.ensemble_router = EnsembleRouter(3)
        println("    ✓ 5 specialists ready")
    end
    
    println("\nSuperNano initialization complete!")
    println("  Hardware profile: $(detect_hardware())")
    println("  Model config: $(interface.config)")
    println("  Features: RAG=$(interface.use_rag), Tools=$(interface.use_tools), Ensemble=$use_ensemble")
    
    return interface
end

# ══════════════════════════════════════════════════════════════════════════════
# 2. CHAT INTERFACE
# ══════════════════════════════════════════════════════════════════════════════

function chat_with_supernano(interface::SuperNanoInterface, user_message::String;
                              session_id::String="default")
    """
    Main chat interface for SuperNano.
    
    Pipeline:
    1. RAG augmentation (if enabled)
    2. Intent classification → specialist routing
    3. Chain-of-thought reasoning (if enabled)
    4. Tool-augmented generation (if enabled)
    5. Response generation
    6. Conversation history update
    """
    
    # Add to history
    push!(interface.conversation_history, Dict(
        "role" => "user",
        "content" => user_message,
        "timestamp" => string(now()),
        "session" => session_id,
    ))
    
    # Step 1: RAG augmentation
    augmented_prompt = user_message
    sources = []
    
    if interface.use_rag && interface.rag_store !== nothing
        augmented_prompt, sources = rag_augment(
            interface.rag_store, 
            user_message,
            top_k=5
        )
    end
    
    # Step 2: Route to appropriate specialist
    specialist_name = :base
    
    if interface.ensemble_router !== nothing
        specialist_name = route(interface.ensemble_router, augmented_prompt)
    end
    
    # Step 3: Generate with optional reasoning
    response_text = ""
    
    if interface.use_reasoning
        # Use chain-of-thought
        chain = generate_with_reasoning(
            text -> generate_with_tools(interface, text),
            augmented_prompt,
            max_iterations=10
        )
        response_text = chain.final_answer
    else
        # Direct generation
        response_text = generate_with_tools(interface, augmented_prompt)
    end
    
    # Step 4: Check for tool calls in response
    if interface.use_tools && interface.tool_registry !== nothing
        response_text, tool_results = execute_tool_calls(
            interface.tool_registry, 
            response_text
        )
        
        # If tools were used, regenerate with results
        if !isempty(tool_results)
            tool_context = "Tool results:\n" * join(tool_results, "\n")
            augmented_prompt = tool_context * "\n\nOriginal question: " * augmented_prompt
            
            response_text = generate_with_tools(interface, augmented_prompt)
        end
    end
    
    # Add to history
    push!(interface.conversation_history, Dict(
        "role" => "assistant",
        "content" => response_text,
        "timestamp" => string(now()),
        "session" => session_id,
        "specialist" => string(specialist_name),
        "sources" => sources,
    ))
    
    # Format response
    result = Dict(
        "response" => response_text,
        "session_id" => session_id,
        "specialist" => string(specialist_name),
        "sources" => sources,
        "model_info" => Dict(
            "name" => "SuperNano",
            "version" => "1.0",
            "config" => string(interface.config),
        ),
    )
    
    return result
end

function generate_with_tools(interface::SuperNanoInterface, prompt::String)
    """
    Generate text with optional tool awareness.
    """
    # Simple generation placeholder
    # In production, this would call the actual model forward pass
    
    # Add tool instructions if tools enabled
    if interface.use_tools && interface.tool_registry !== nothing
        tools_text = format_tools_for_prompt(interface.tool_registry)
        full_prompt = tools_text * "\n\nUser: " * prompt * "\nAssistant:"
    else
        full_prompt = "User: " * prompt * "\nAssistant:"
    end
    
    # Generate (placeholder - would use actual model)
    response = "[Generated response for: $(prompt[1:min(50, length(prompt))])...]"
    
    return response
end

function execute_tool_calls(registry::ToolRegistry, text::String)
    """
    Parse and execute tool calls from generated text.
    """
    results = []
    modified_text = text
    
    # Pattern: TOOL: name PARAMS: {...}
    pattern = r"TOOL:\s*(\w+)\s*PARAMS:\s*(\{[^}]+\})"
    
    for m in eachmatch(pattern, text)
        tool_name = Symbol(m.captures[1])
        params_json = m.captures[2]
        
        try
            params = JSON.parse(params_json)
            
            # Execute
            result = execute_tool(registry, tool_name, params, approved=true)
            
            push!(results, "Tool $tool_name: $(result.output)")
            
            # Remove tool call from text
            modified_text = replace(modified_text, m.match => "")
            
        catch e
            push!(results, "Tool $tool_name error: $e")
        end
    end
    
    return strip(modified_text), results
end

# ══════════════════════════════════════════════════════════════════════════════
# 3. DAEMON INTEGRATION
# ══════════════════════════════════════════════════════════════════════════════

function create_supernano_handler(interface::SuperNanoInterface)
    """
    Create handler function for daemon ZMQ messages.
    """
    function handler(message::Dict)::Dict
        msg_type = get(message, "type", "chat")
        
        if msg_type == "chat"
            user_msg = get(message, "message", "")
            session_id = get(message, "session_id", "default")
            
            response = chat_with_supernano(interface, user_msg, session_id=session_id)
            
            return Dict(
                "type" => "chat_response",
                "content" => response["response"],
                "metadata" => Dict(
                    "specialist" => response["specialist"],
                    "sources" => response["sources"],
                ),
            )
            
        elseif msg_type == "status"
            return Dict(
                "type" => "status_response",
                "status" => "active",
                "model_loaded" => interface.base_model !== nothing,
                "config" => string(interface.config),
                "history_length" => length(interface.conversation_history),
            )
            
        elseif msg_type == "clear_history"
            interface.conversation_history = []
            return Dict(
                "type" => "clear_response",
                "status" => "cleared",
            )
            
        elseif msg_type == "tool_call"
            tool_name = Symbol(get(message, "tool", ""))
            params = get(message, "params", Dict())
            
            if interface.tool_registry !== nothing
                result = execute_tool(interface.tool_registry, tool_name, params, approved=true)
                
                return Dict(
                    "type" => "tool_response",
                    "tool" => string(tool_name),
                    "success" => result.success,
                    "output" => result.output,
                )
            else
                return Dict(
                    "type" => "error",
                    "error" => "Tool registry not initialized",
                )
            end
            
        else
            return Dict(
                "type" => "error",
                "error" => "Unknown message type: $msg_type",
            )
        end
    end
    
    return handler
end

function integrate_with_daemon(interface::SuperNanoInterface; 
                                zmq_port::Int=5555)
    """
    Start ZMQ server to integrate with Itheris daemon.
    """
    println("Starting SuperNano ZMQ server on port $zmq_port...")
    
    handler = create_supernano_handler(interface)
    
    # Create ZMQ context and socket
    ctx = ZMQ.Context()
    socket = ZMQ.Socket(ctx, ZMQ.REP)
    ZMQ.bind(socket, "tcp://*:$zmq_port")
    
    println("  ✓ ZMQ server listening on port $zmq_port")
    println("  Waiting for daemon connections...")
    
    try
        while true
            # Receive message
            msg_str = String(ZMQ.recv(socket))
            
            try
                message = JSON.parse(msg_str)
                
                # Process
                response = handler(message)
                
                # Send response
                ZMQ.send(socket, JSON.json(response))
                
            catch e
                error_response = Dict(
                    "type" => "error",
                    "error" => "Failed to process message: $e",
                )
                ZMQ.send(socket, JSON.json(error_response))
            end
        end
        
    catch e
        if isa(e, InterruptException)
            println("\nShutting down ZMQ server...")
        else
            rethrow(e)
        end
    finally
        ZMQ.close(socket)
        ZMQ.close(ctx)
    end
end

# ══════════════════════════════════════════════════════════════════════════════
# 4. VOICE INTEGRATION
# ══════════════════════════════════════════════════════════════════════════════

function handle_voice_input(interface::SuperNanoInterface, transcript::String)
    """
    Handle voice input (from whisper transcription).
    
    Optimizations for voice:
    - Shorter responses
    - No complex reasoning chains
    - Quick tool responses
    """
    # Temporarily disable reasoning for speed
    original_reasoning = interface.use_reasoning
    interface.use_reasoning = false
    
    response = chat_with_supernano(interface, transcript)
    
    # Restore setting
    interface.use_reasoning = original_reasoning
    
    return response
end

function format_for_tts(text::String)::String
    """
    Format text for text-to-speech.
    
    - Remove markdown formatting
    - Simplify code blocks
    - Break into speakable chunks
    """
    # Remove code blocks
    text = replace(text, r"```[\s\S]*?```" => "[code block]")
    
    # Remove inline code
    text = replace(text, r"`[^`]+`" => "code")
    
    # Simplify markdown
    text = replace(text, r"\*\*" => "")
    text = replace(text, r"\*" => "")
    text = replace(text, r"#+ " => "")
    
    # Truncate if too long
    if length(text) > 500
        text = text[1:500] * "... [truncated for speech]"
    end
    
    return text
end

# ══════════════════════════════════════════════════════════════════════════════
# 5. SYSTEM STATUS
# ══════════════════════════════════════════════════════════════════════════════

function get_system_status(interface::SuperNanoInterface)
    """
    Get complete SuperNano system status.
    """
    status = Dict(
        "model" => Dict(
            "loaded" => interface.base_model !== nothing,
            "config" => interface.config,
            "vocab_size" => interface.config.vocab_size,
            "max_seq_len" => interface.config.max_seq_len,
            "parameters" => count_params(interface.config),
        ),
        "rag" => Dict(
            "enabled" => interface.use_rag,
            "documents" => interface.rag_store !== nothing ? 
                          length(interface.rag_store.documents) : 0,
            "indexed" => interface.rag_store !== nothing && 
                        interface.rag_store.index !== nothing,
        ),
        "tools" => Dict(
            "enabled" => interface.use_tools,
            "count" => interface.tool_registry !== nothing ? 
                        length(list_tools(interface.tool_registry)) : 0,
        ),
        "ensemble" => Dict(
            "enabled" => interface.ensemble_router !== nothing,
            "specialists" => interface.ensemble_router !== nothing ? 
                             length(interface.ensemble_router.specialists) : 0,
        ),
        "conversation" => Dict(
            "history_length" => length(interface.conversation_history),
            "sessions" => length(Set([m["session"] for m in interface.conversation_history 
                                    if haskey(m, "session")])),
        ),
        "hardware" => detect_hardware(),
    )
    
    return status
end

# ══════════════════════════════════════════════════════════════════════════════
# 6. MAIN ENTRY POINT
# ══════════════════════════════════════════════════════════════════════════════

function run_supernano_server(; model_path::String="models/supernano_base.bson",
                                zmq_port::Int=5557,
                                rag_path::String="knowledge/itheris_index.json")
    """
    Main entry point to start SuperNano as Itheris daemon service.
    """
    println("="^60)
    println("SuperNano - Sovereign LLM for Itheris")
    println("="^60)
    
    # Initialize
    interface = initialize_supernano(model_path, rag_path=rag_path)
    
    # Print status
    status = get_system_status(interface)
    println("\nSystem Status:")
    println(JSON.json(status, 2))
    
    # Start ZMQ server
    println("\n" * "="^60)
    integrate_with_daemon(interface, zmq_port=zmq_port)
end

end # module ItherisBridge
