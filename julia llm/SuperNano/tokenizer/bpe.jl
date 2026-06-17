# BPE Tokenizer for SuperNano
# 
# Byte-Pair Encoding: Efficient subword tokenization
# 32k vocab trained on Itheris corpus + Julia + general programming

module BPETokenizer

export Tokenizer, train_bpe, encode, decode, save_tokenizer, load_tokenizer

using JSON

struct Tokenizer
    vocab::Dict{String, Int}        # token -> id
    merges::Vector{Tuple{String, String}}  # merge rules
    special_tokens::Dict{String, Int}
end

function Tokenizer()
    # Default with special tokens
    special = Dict(
        "<pad>" => 0,
        "<unk>" => 1,
        "<s>" => 2,
        "</s>" => 3,
    )
    return Tokenizer(Dict(), [], special)
end

# ══════════════════════════════════════════════════════════════════════════════
# 1. PRETOKENIZATION
# ══════════════════════════════════════════════════════════════════════════════

function pretokenize(text::String)
    # Simple pretokenization: split on whitespace and punctuation
    # Keep words and punctuation as separate tokens
    tokens = String[]
    current = ""
    
    for char in text
        if isspace(char)
            if !isempty(current)
                push!(tokens, current)
                current = ""
            end
        elseif ispunct(char)
            if !isempty(current)
                push!(tokens, current)
                current = ""
            end
            push!(tokens, string(char))
        else
            current *= string(char)
        end
    end
    
    if !isempty(current)
        push!(tokens, current)
    end
    
    return tokens
end

# ══════════════════════════════════════════════════════════════════════════════
# 2. BYTE-LEVEL BPE (GPT-2 STYLE)
# ══════════════════════════════════════════════════════════════════════════════

function bytes_to_unicode()
    # Return mapping of bytes to unicode chars
    # This ensures all 256 bytes map to valid unicode
    bs = Int[]
    for b in 0:255
        if !(0x81 <= b <= 0x8F) && !(0x91 <= b <= 0x9F) && b < 0xA0
            push!(bs, b)
        end
    end
    
    cs = copy(bs)
    n = 0
    for b in 0:255
        if b in bs
            continue
        end
        push!(bs, b)
        push!(cs, 256 + n)
        n += 1
    end
    
    return Dict(b => Char(c) for (b, c) in zip(bs, cs))
end

const BYTE_ENCODER = bytes_to_unicode()
const BYTE_DECODER = Dict(v => k for (k, v) in BYTE_ENCODER)

function encode_bytes(text::String)
    # Convert text to byte sequence using byte encoder
    bytes = codeunits(text)
    return join(BYTE_ENCODER[b] for b in bytes)
end

function decode_bytes(tokens::Vector{String})
    # Convert tokens back to text
    # Strip </w> markers before byte decoding
    cleaned_tokens = [replace(t, "</w>" => "") for t in tokens]
    text = join(cleaned_tokens)
    bytes = UInt8[]
    for c in text
        if haskey(BYTE_DECODER, c)
            push!(bytes, BYTE_DECODER[c])
        end
    end
    return String(bytes)
end

# ══════════════════════════════════════════════════════════════════════════════
# 3. BPE TRAINING
# ══════════════════════════════════════════════════════════════════════════════

function get_word_counts(texts::Vector{String})
    # Get word frequencies after pretokenization and byte encoding
    counts = Dict{Vector{String}, Int}()
    
    for text in texts
        words = pretokenize(text)
        for word in words
            # Encode bytes and split into chars
            encoded = encode_bytes(word)
            chars = [string(c) for c in encoded]
            chars[end] = chars[end] * "</w>"  # End-of-word marker
            
            word_tuple = tuple(chars...)
            counts[chars] = get(counts, chars, 0) + 1
        end
    end
    
    return counts
end

function get_pairs(word::Vector{String})
    # Get all adjacent pairs in a word
    pairs = Set{Tuple{String, String}}()
    for i in 1:length(word)-1
        push!(pairs, (word[i], word[i+1]))
    end
    return pairs
end

function train_bpe(texts::Vector{String}, vocab_size::Int=32000)::Tokenizer
    println("Training BPE tokenizer on $(length(texts)) documents...")
    
    # Get word frequencies
    word_counts = get_word_counts(texts)
    println("  Unique words: $(length(word_counts))")
    
    # Initialize vocabulary with individual bytes
    vocab = Dict{String, Int}()
    for b in 0:255
        vocab[string(BYTE_ENCODER[b])] = b
    end
    
    # Add special tokens
    special = Dict("<pad>" => 0, "<unk>" => 1, "<s>" => 2, "</s>" => 3)
    for (token, id) in special
        vocab[token] = id
    end
    
    # Reserve space for merge tokens
    next_id = 256
    
    # BPE merges
    merges = Tuple{String, String}[]
    
    # Iteratively merge most frequent pairs
    num_merges = min(vocab_size - 256, 10000)
    
    for merge_idx in 1:num_merges
        # Count pair frequencies
        pair_counts = Dict{Tuple{String, String}, Int}()
        
        for (word, count) in word_counts
            pairs = get_pairs(word)
            for pair in pairs
                pair_counts[pair] = get(pair_counts, pair, 0) + count
            end
        end
        
        if isempty(pair_counts)
            break
        end
        
        # Find most frequent pair
        best_pair = argmax(pair_counts)
        best_count = pair_counts[best_pair]
        
        if best_count < 2
            break
        end
        
        # Merge this pair
        bigram = best_pair[1] * best_pair[2]
        vocab[bigram] = next_id
        next_id += 1
        push!(merges, best_pair)
        
        # Update all words
        new_word_counts = Dict{Vector{String}, Int}()
        for (word, count) in word_counts
            new_word = merge_in_word(word, best_pair)
            new_word_counts[new_word] = get(new_word_counts, new_word, 0) + count
        end
        word_counts = new_word_counts
        
        if merge_idx % 1000 == 0
            println("  Merge $merge_idx/$(num_merges): '$(best_pair[1])' + '$(best_pair[2])' = '$bigram' (count: $best_count)")
        end
    end
    
    println("  Final vocab size: $(length(vocab))")
    println("  Total merges: $(length(merges))")
    
    return Tokenizer(vocab, merges, special)
end

function merge_in_word(word::Vector{String}, pair::Tuple{String, String})
    # Apply merge to a single word
    result = String[]
    i = 1
    
    while i <= length(word)
        if i < length(word) && word[i] == pair[1] && word[i+1] == pair[2]
            push!(result, pair[1] * pair[2])
            i += 2
        else
            push!(result, word[i])
            i += 1
        end
    end
    
    return result
end

# ══════════════════════════════════════════════════════════════════════════════
# 4. ENCODE / DECODE
# ══════════════════════════════════════════════════════════════════════════════

function encode(tokenizer::Tokenizer, text::String; add_special::Bool=true)
    # Tokenize text using BPE
    words = pretokenize(text)
    tokens = Int[]
    
    if add_special
        push!(tokens, tokenizer.special_tokens["<s>"])
    end
    
    for word in words
        # Byte encode
        encoded = encode_bytes(word)
        chars = [string(c) for c in encoded]
        chars[end] = chars[end] * "</w>"
        
        # Apply merges in order
        for merge in tokenizer.merges
            chars = merge_in_word(chars, merge)
        end
        
        # Convert to token IDs
        for token in chars
            id = get(tokenizer.vocab, token, tokenizer.special_tokens["<unk>"])
            push!(tokens, id)
        end
    end
    
    if add_special
        push!(tokens, tokenizer.special_tokens["</s>"])
    end
    
    return tokens
end

function decode(tokenizer::Tokenizer, token_ids::Vector{Int}; skip_special::Bool=true)
    # Convert token IDs back to text
    # Build reverse vocab
    id_to_token = Dict(id => token for (token, id) in tokenizer.vocab)
    
    tokens = String[]
    for id in token_ids
        if skip_special && id in values(tokenizer.special_tokens)
            continue
        end
        
        token = get(id_to_token, id, "<unk>")
        push!(tokens, token)
    end
    
    return decode_bytes(tokens)
end

# ══════════════════════════════════════════════════════════════════════════════
# 5. SAVE / LOAD
# ══════════════════════════════════════════════════════════════════════════════

function save_tokenizer(tokenizer::Tokenizer, path::String)
    data = Dict(
        "vocab" => tokenizer.vocab,
        "merges" => [m[1] * " " * m[2] for m in tokenizer.merges],
        "special_tokens" => tokenizer.special_tokens,
    )
    
    open(path, "w") do f
        JSON.print(f, data, 2)
    end
    
    println("Saved tokenizer to $path ($(length(tokenizer.vocab)) tokens)")
end

function load_tokenizer(path::String)::Tokenizer
    data = JSON.parsefile(path)
    
    vocab = Dict{String, Int}(k => v for (k, v) in data["vocab"])
    
    merges = Tuple{String, String}[]
    for m in data["merges"]
        parts = split(m, " ")
        push!(merges, (parts[1], parts[2]))
    end
    
    special = Dict{String, Int}(k => v for (k, v) in data["special_tokens"])
    
    return Tokenizer(vocab, merges, special)
end

# ══════════════════════════════════════════════════════════════════════════════
# 6. TRAINING FROM CORPUS
# ══════════════════════════════════════════════════════════════════════════════

function train_on_corpus(corpus_path::String, vocab_size::Int=32000; output_path=nothing)
    println("Loading corpus from $corpus_path...")
    
    # Load documents
    texts = String[]
    
    if isfile(corpus_path)
        # Single file
        content = read(corpus_path, String)
        # Split into documents (paragraphs)
        docs = split(content, r"\n\n+")
        append!(texts, strip.(docs))
    elseif isdir(corpus_path)
        # Directory of files
        for file in readdir(corpus_path, join=true)
            if endswith(file, ".txt") || endswith(file, ".md") || endswith(file, ".jl")
                content = read(file, String)
                push!(texts, content)
            end
        end
    end
    
    println("Loaded $(length(texts)) documents")
    
    # Train BPE
    tokenizer = train_bpe(texts, vocab_size)
    
    # Save if path provided
    if output_path !== nothing
        save_tokenizer(tokenizer, output_path)
    end
    
    return tokenizer
end

end # module BPETokenizer
