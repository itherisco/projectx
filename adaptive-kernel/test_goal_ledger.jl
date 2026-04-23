using Dates
using JSON3

const PROJECT_ROOT = joinpath(dirname(@__DIR__))
const DATA_DIR = get(ENV, "ITHERIS_DATA_DIR", joinpath(homedir(), ".itheris"))
const MEMORY_DIR = joinpath(DATA_DIR, "memory")
const GOAL_LEDGER_DIR = joinpath(MEMORY_DIR, "goal_ledger")

function load_goal_ledger()::Vector{Dict}
    if !isdir(GOAL_LEDGER_DIR)
        @warn "Goal ledger directory not found: $(GOAL_LEDGER_DIR)"
        return Dict[]
    end
    
    entries = Dict[]
    
    for file in readdir(GOAL_LEDGER_DIR, join=true)
        if endswith(file, ".json")
            try
                entry = JSON3.read(read(file, String), Dict)
                push!(entries, entry)
            catch e
                @warn "Failed to load goal entry: $(file) - $(e)"
            end
        end
    end
    
    @info "Loaded $(length(entries)) goal entries from ledger"
    return entries
end

println("Testing goal ledger load...")
entries = load_goal_ledger()
println("Loaded $(length(entries)) entries")
