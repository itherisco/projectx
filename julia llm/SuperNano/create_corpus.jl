#!/usr/bin/env julia

include("training/pipeline.jl")
using .TrainingPipeline

println("="^60)
println("Creating SuperNano Training Corpus")
println("="^60)

train_file, eval_file = create_training_corpus("$(homedir())/projectx", "training_data")

# Check sizes
train_size = stat(train_file).size / 1024
eval_size = stat(eval_file).size / 1024

println("\nCorpus Statistics:")
println("  Train file: $(round(train_size, digits=1)) KB")
println("  Eval file:  $(round(eval_size, digits=1)) KB")
println("  Total:      $(round(train_size + eval_size, digits=1)) KB")

# Count documents
train_content = read(train_file, String)
eval_content = read(eval_file, String)
train_docs = count(==("===DOCUMENT_BOUNDARY==="), split(train_content, "\n"))
eval_docs = count(==("===DOCUMENT_BOUNDARY==="), split(eval_content, "\n"))

println("\nDocument Count:")
println("  Training documents: $train_docs")
println("  Eval documents: $eval_docs")
println("  Total documents: $(train_docs + eval_docs)")

println("\n" * "="^60)
println("Corpus creation complete!")
println("="^60)
