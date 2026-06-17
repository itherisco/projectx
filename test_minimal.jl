# Minimal test for SuperNano with NLP bias - reduced scale for RAM safety
using Random
using Statistics

println("Testing minimal SuperNano setup...")

# Load SuperNano BPE tokenizer only
include("julia llm/SuperNano/tokenizer/bpe.jl")
println("✅ BPE tokenizer loaded")

# Test tokenizer fix
tokenizer_path = "julia llm/SuperNano/tokenizer.json"
if isfile(tokenizer_path)
    tokenizer = BPETokenizer.load_tokenizer(tokenizer_path)
    println("Tokenizer vocab size: $(length(tokenizer.vocab))")
    
    # Check for </w> in vocab
    w_ending = filter(k -> occursin("</w>", k), collect(keys(tokenizer.vocab)))
    println("Tokens with </w>: $(length(w_ending)) (e.g., \"$(first(w_ending, 3)...)\")")
end

println("✅ Minimal test complete")