# serve.jl — Julia ↔ Rust IPC Inference Server
# Deps: Sockets, JLD2 (stdlib Sockets, no extras)
#
# ┌─────────────────────────────────────────────────────────────────────────┐
# │                    BINARY PROTOCOL (little-endian)                      │
# │                                                                         │
# │  Rust → Julia (request):                                                │
# │    [4 bytes: seq_len as u32] [seq_len × 4 bytes: token_ids as i32]     │
# │                                                                         │
# │  Julia → Rust (response):                                               │
# │    [4 bytes: vocab_size as u32] [vocab_size × 4 bytes: logits as f32]  │
# │                                                                         │
# │  Rust samples from the logits and decides the next token.               │
# │  This keeps non-deterministic sampling policy in Rust.                  │
# └─────────────────────────────────────────────────────────────────────────┘
#
# Usage:
#   julia serve.jl                            (uses default socket path)
#   julia serve.jl /tmp/my_custom.sock        (custom socket path)
#   julia serve.jl /tmp/nanoLLM.sock itheris_cortex.jld2

include("NanoLLM.jl")
using .NanoLLM
using Sockets, JLD2, Printf

const DEFAULT_SOCKET = "/tmp/nanoLLM.sock"
const DEFAULT_WEIGHTS = "itheris_cortex.jld2"

# ══════════════════════════════════════════════════════════════════════════════
# 1. LOAD MODEL FROM DISK
# ══════════════════════════════════════════════════════════════════════════════
function load_model(weights_path::String)
    println("Loading weights from: $weights_path")
    @load weights_path ps config char2id id2char
    println("Model loaded — vocab=$(config.vocab_size), embed=$(config.embed_dim), layers=$(config.num_layers)")
    np = count_params(ps)
    println("Parameters: $np")
    return ps, config, char2id, id2char
end

# ══════════════════════════════════════════════════════════════════════════════
# 2. SINGLE INFERENCE CALL
#    Accepts raw token IDs, returns logits for the LAST token position.
#    Rust uses these logits to sample the next token.
# ══════════════════════════════════════════════════════════════════════════════
function infer(token_ids::Vector{Int32}, ps, config::LLMConfig)
    # Clamp to context window
    ids = Int32.(token_ids[max(1, end - config.max_seq_len + 1):end])
    xb  = reshape(ids, :, 1)          # (seq_len, 1)

    # Forward pass — no gradient needed at inference time
    logits = forward(xb, ps, config)  # (V, seq_len, 1)
    return logits[:, end, 1]          # last token logits: (V,)
end

# ══════════════════════════════════════════════════════════════════════════════
# 3. CONNECTION HANDLER
#    Each connection from Rust is handled synchronously (one request at a time).
#    For concurrent connections, wrap in @async (but single-threaded is safer
#    on constrained hardware — no BLAS thread contention).
# ══════════════════════════════════════════════════════════════════════════════
function handle_connection(conn::IO, ps, config::LLMConfig)
    requests = 0
    try
        while isopen(conn)
            # ── Read request ──────────────────────────────────────────────────
            # 4 bytes → seq_len (u32, little-endian)
            hdr = read(conn, 4)
            length(hdr) < 4 && break                      # client disconnected

            seq_len = reinterpret(UInt32, hdr)[1] |> Int

            if seq_len == 0 || seq_len > 2048
                @warn "Invalid seq_len=$seq_len — dropping connection"
                break
            end

            # seq_len × 4 bytes → token IDs (i32, little-endian)
            body = read(conn, seq_len * 4)
            length(body) < seq_len * 4 && break

            token_ids = reinterpret(Int32, body)          # zero-copy view

            # ── Inference ─────────────────────────────────────────────────────
            t0     = time_ns()
            logits = infer(token_ids, ps, config)         # (V,) Float32
            elapsed_ms = (time_ns() - t0) / 1e6

            # ── Send response ─────────────────────────────────────────────────
            # 4 bytes: vocab_size (u32)
            write(conn, reinterpret(UInt8, [UInt32(config.vocab_size)]))
            # vocab_size × 4 bytes: logits (f32)
            write(conn, reinterpret(UInt8, Float32.(logits)))

            requests += 1
            @printf("  req=%d  seq=%d  t=%.1fms\n", requests, seq_len, elapsed_ms)
        end
    catch e
        e isa EOFError || @warn "Connection error: $e"
    finally
        close(conn)
        println("Connection closed after $requests requests.")
    end
end

# ══════════════════════════════════════════════════════════════════════════════
# 4. SERVER LOOP
# ══════════════════════════════════════════════════════════════════════════════
function start_server(socket_path::String, weights_path::String)
    ps, config, char2id, id2char = load_model(weights_path)

    # Clean up stale socket file from a previous crash
    isfile(socket_path) && rm(socket_path)

    server = listen(socket_path)
    println("\n══ NanoLLM IPC Server ══")
    println("Socket : $socket_path")
    println("Ready  : waiting for Rust daemon...\n")

    try
        while true
            conn = accept(server)
            println("Rust daemon connected.")
            handle_connection(conn, ps, config)
        end
    catch e
        e isa InterruptException || rethrow(e)
        println("\nServer shut down cleanly.")
    finally
        close(server)
        isfile(socket_path) && rm(socket_path)
    end
end

# ══════════════════════════════════════════════════════════════════════════════
# 5. ENTRY POINT
# ══════════════════════════════════════════════════════════════════════════════
if abspath(PROGRAM_FILE) == @__FILE__
    socket_path  = length(ARGS) >= 1 ? ARGS[1] : DEFAULT_SOCKET
    weights_path = length(ARGS) >= 2 ? ARGS[2] : DEFAULT_WEIGHTS

    if !isfile(weights_path)
        println("""
ERROR: Weights file not found: $weights_path

Run training first:
    julia train.jl

Then start the server:
    julia serve.jl
""")
        exit(1)
    end

    start_server(socket_path, weights_path)
end
