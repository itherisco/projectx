module NanoLLMBridge

using ..SocketConnector
using Sockets

const DEFAULT_SOCKET_PATH = "/tmp/nanoLLM.sock"
const VOCAB_SIZE = 256

function _get_socket_path()
    return get(ENV, "ITHERIS_NANOLLM_SOCKET", DEFAULT_SOCKET_PATH)
end

function is_available()::Bool
    socket_path = _get_socket_path()
    isfile(socket_path)
end

function _connect()
    socket_path = _get_socket_path()
    if !isfile(socket_path)
        error("NanoLLM socket not found: $socket_path. Run 'julia serve.jl' first.")
    end
    return Sockets.connect(socket_path)
end

function infer(token_ids::Vector{Int32})::Vector{Float32}
    conn = _connect()
    try
        seq_len = UInt32(length(token_ids))
        write(conn, reinterpret(UInt8, [seq_len]))
        
        for id in token_ids
            write(conn, reinterpret(UInt8, [id]))
        end
        
        hdr = read(conn, 4)
        vocab_size = reinterpret(UInt32, hdr)[1] |> Int
        
        logit_bytes = read(conn, vocab_size * 4)
        logits = Vector{Float32}(undef, vocab_size)
        for i in 1:vocab_size
            logits[i] = reinterpret(Float32, logit_bytes[(i-1)*4+1:i*4])[1]
        end
        
        return logits
    finally
        close(conn)
    end
end

function greedy_next(token_ids::Vector{Int32})::Int32
    logits = infer(token_ids)
    max_idx = 1
    max_val = logits[1]
    for i in 2:length(logits)
        if logits[i] > max_val
            max_val = logits[i]
            max_idx = i
        end
    end
    return max_idx - 1
end

function sample_next(token_ids::Vector{Int32}, temperature::Float32)::Int32
    logits = infer(token_ids)
    
    max_l = maximum(logits)
    exps = [(l - max_l) / temperature |> exp for l in logits]
    sum_exps = sum(exps)
    probs = [e / sum_exps for e in exps]
    
    r = rand(Float32)
    cum = Float32(0)
    for (i, p) in enumerate(probs)
        cum += p
        if cum >= r
            return i - 1
        end
    end
    return length(probs) - 1
end

function encode(text::String)::Vector{Int32}
    bytes = Vector{Int32}(undef, sizeof(text))
    bytes_arr = reinterpret(Int32, codeunits(text))
    for i in 1:sizeof(text)
        bytes[i] = bytes_arr[i]
    end
    return bytes
end

function decode(token_ids::Vector{Int32})::String
    bytes = Vector{UInt8}(undef, length(token_ids))
    for (i, id) in enumerate(token_ids)
        bytes[i] = UInt8(clamp(id, 0, 255))
    end
    return String(bytes)
end

function generate(prompt::String; max_tokens::Int=128, temperature::Float32=0.7)::String
    token_ids = encode(prompt)
    eos_token = Int32(0)
    
    for _ in 1:max_tokens
        next_token = temperature > 0.0 ? 
            sample_next(token_ids, temperature) : 
            greedy_next(token_ids)
        
        if next_token == eos_token
            break
        end
        
        push!(token_ids, next_token)
    end
    
    return decode(token_ids)
end

function query(prompt::String; system::String="", max_tokens::Int=256, temperature::Float32=0.7)::String
    full_prompt = isempty(system) ? prompt : "$system\n\n$prompt"
    return generate(full_prompt; max_tokens, temperature)
end

function embed(text::String)::Vector{Float32}
    return query(text; max_tokens=1, temperature=0.0) |> encode |> infer
end

function speak(text::String)::Nothing
    println("[NanoLLM]: $text")
    nothing
end

export query, speak, embed, is_available, generate, encode, decode

end # module