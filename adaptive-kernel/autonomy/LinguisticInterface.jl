# LinguisticInterface.jl - Sovereign Linguistic Interface
# Enable natural language "Philosophical Missions" decomposition
# Lightweight semantic parser without heavy LLMs

module LinguisticInterface

using Dates
using JSON3

# Import logging
include(joinpath(@__DIR__, "..", "src", "Logging.jl"))
using .ItherisLogging

export parse_mission, get_domain_keywords

# ============================================================================
# MISSION DOMAIN DEFINITIONS
# ============================================================================

const MISSION_DOMAINS = Dict(
    "STABILITY" => [
        "health", "stable", "optimize", "performance", "memory", "efficient",
        "reliable", "maintain", "robust", "system", "running", "better",
        "improve", "longevity", "resources", "usage", "monitor", "check"
    ],
    "SOVEREIGNTY" => [
        "security", "verify", "defense", "perimeter", "doctrine", "warden",
        "audit", "logs", "heartbeat", "protect", "guard", "enforce",
        "integrity", "secure", "trust", "validate", "authorize"
    ],
    "CURIOSITY" => [
        "explore", "investigate", "learn", "discover", "environment",
        "analyze", "recon", "scan", "examine", "understand", "observe",
        "local", "surroundings", "knowledge", "research", "probe"
    ]
)

# ============================================================================
# MISSION PARSING
# ============================================================================

"""
    parse_mission(text::String)::Dict

Parse a natural language mission statement and identify its domain.

Uses keyword-concept matrix similarity to classify missions into domains:
- STABILITY: System health, optimization, performance
- SOVEREIGNTY: Security, verification, doctrine enforcement
- CURIOSITY: Exploration, investigation, learning

# Arguments
- `text::String`: Natural language mission (e.g., "Ensure system longevity")

# Returns
- `Dict` with domain, confidence, keywords_matched, and reasoning
"""
function parse_mission(text::String)::Dict
    if isempty(strip(text))
        return Dict(
            "domain" => "UNKNOWN",
            "confidence" => 0.0,
            "keywords_matched" => String[],
            "reasoning" => "Empty mission text"
        )
    end

    text_lower = lowercase(strip(text))
    words = split(text_lower, r"[^\w]+")

    # Calculate similarity scores for each domain
    domain_scores = Dict{String, Float64}()
    matched_keywords = Dict{String, Vector{String}}()

    for (domain, keywords) in MISSION_DOMAINS
        score = 0.0
        matches = String[]

        for word in words
            if word in keywords
                score += 1.0  # Exact match
                push!(matches, word)
            else
                # Check for partial matches (word contains keyword or vice versa)
                for keyword in keywords
                    if occursin(keyword, word) || occursin(word, keyword)
                        score += 0.8  # Partial match
                        push!(matches, word)
                        break
                    end
                end
            end
        end

        # Normalize by text length (shorter texts get higher relative scores)
        text_length = length(words)
        domain_scores[domain] = score / max(text_length, 1)
        matched_keywords[domain] = matches
    end

    # Find the domain with highest score
    max_score = 0.0
    best_domain = "UNKNOWN"
    best_matches = String[]

    for (domain, score) in domain_scores
        if score > max_score
            max_score = score
            best_domain = domain
            best_matches = matched_keywords[domain]
        end
    end

    # Calculate confidence (0.0 to 1.0)
    confidence = min(max_score * 2.0, 1.0)  # Scale and cap at 1.0

    # Generate reasoning
    reasoning = if confidence > 0.7
        "Strong match: keywords $(join(best_matches, ", ")) indicate $(best_domain) domain"
    elseif confidence > 0.4
        "Moderate match: keywords $(join(best_matches, ", ")) suggest $(best_domain) domain"
    elseif !isempty(best_matches)
        "Weak match: found $(join(best_matches, ", ")) but confidence low"
    else
        "No clear domain match found"
    end

    result = Dict(
        "domain" => best_domain,
        "confidence" => round(confidence, digits=2),
        "keywords_matched" => best_matches,
        "reasoning" => reasoning,
        "timestamp" => string(now())
    )

    # Log the parsing
    @info "LinguisticInterface: Mission parsed" domain=best_domain confidence=confidence text=text
    # autonomy_log("Mission parsed", Dict(
    #     "text" => text,
    #     "domain" => best_domain,
    #     "confidence" => confidence,
    #     "keywords" => best_matches
    # ))

    return result
end

"""
    get_domain_keywords(domain::String)::Vector{String}

Get the keywords associated with a specific mission domain.

# Arguments
- `domain::String`: Domain name (STABILITY, SOVEREIGNTY, CURIOSITY)

# Returns
- `Vector{String}`: Keywords for the domain
"""
function get_domain_keywords(domain::String)::Vector{String}
    return get(MISSION_DOMAINS, domain, String[])
end

end  # module LinguisticInterface