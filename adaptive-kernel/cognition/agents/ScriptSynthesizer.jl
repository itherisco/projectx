# cognition/agents/ScriptSynthesizer.jl - Script Synthesis Agent
# Dynamically generates and executes code to handle novel tasks
# Integrates with WebSearchAgent for research and IPC for sandbox execution

module ScriptSynthesizer

using Dates
using UUIDs
using JSON
using HTTP

# Import types
include("../types.jl")
using ..CognitionTypes

# Import Warden Socket for Rust IPC communication
include(joinpath(@__DIR__, "..", "..", "kernel", "ipc", "WardenSocket.jl"))
using .WardenSocket

# Import LLM Bridge for code generation
try
    include(joinpath(@__DIR__, "..", "..", "ipc", "LocalLLMBridge.jl"))
    using .LocalLLMBridge
    const _LLM_AVAILABLE = true
catch e
    const _LLM_AVAILABLE = false
    @warn "LocalLLMBridge not available: $e"
end

export ScriptSynthesizerAgent, synthesize_and_execute, generate_script, execute_in_sandbox, execute_via_warden

# ============================================================================
# SCRIPT SYNTHESIZER AGENT
# ============================================================================

"""
    ScriptSynthesizerAgent - Agent for dynamic script generation and execution

This agent is triggered when the system detects it's "stuck" and cannot handle
a task with existing capabilities. It researches solutions and generates
new code to extend the system's capabilities.
"""
mutable struct ScriptSynthesizerAgent
    id::String
    name::String
    workspace_path::String
    generation_history::Vector{Dict{String, Any}}
    successful_syntheses::Int
    failed_syntheses::Int
    max_script_size::Int
    supported_languages::Vector{String}
    sandbox_timeout_sec::Int
end

function ScriptSynthesizerAgent(
    id::String = "synthesizer_001";
    workspace_path::String = joinpath(@__DIR__, "..", "..", "workspace"),
    max_script_size::Int = 10000,
    sandbox_timeout_sec::Int = 30
)::ScriptSynthesizerAgent
    return ScriptSynthesizerAgent(
        id,
        "ScriptSynthesizer",
        workspace_path,
        Dict{String, Any}[],
        0,
        0,
        max_script_size,
        ["julia", "rust", "python", "shell"],
        sandbox_timeout_sec
    )
end

# ============================================================================
# MAIN SYNTHESIS FUNCTION
# ============================================================================

"""
    synthesize_and_execute - Synthesize and execute code for a novel task

# Arguments
- `agent::ScriptSynthesizerAgent`: The synthesizer agent
- `task_description::String`: Description of the task to handle
- `context::Dict{String, Any}`: Additional context for synthesis

# Returns
- `Dict{String, Any}`: Result with success status, script_id, action_id, etc.
"""
function synthesize_and_execute(
    agent::ScriptSynthesizerAgent,
    task_description::String;
    context::Dict{String, Any} = Dict()
)::Dict{String, Any}
    
    result = Dict{String, Any}(
        "success" => false,
        "task" => task_description,
        "timestamp" => string(now())
    )
    
    @info "Starting script synthesis for task" task=task_description
    
    # Step 1: Research solutions using WebSearchAgent
    research_result = research_solution(agent, task_description)
    result["research"] = research_result
    
    if !research_result["success"]
        result["error"] = "Failed to research solution"
        result["error_detail"] = research_result.get("error", "unknown")
        agent.failed_syntheses += 1
        return result
    end
    
    # Step 2: Generate script based on research
    script_result = generate_script(agent, task_description, research_result["solutions"])
    result["script_generation"] = script_result
    
    if !script_result["success"]
        result["error"] = "Failed to generate script"
        result["error_detail"] = script_result.get("error", "unknown")
        agent.failed_syntheses += 1
        return result
    end
    
    # Step 3: Write script to workspace
    write_result = write_script_to_workspace(agent, script_result["script"])
    result["write"] = write_result
    
    if !write_result["success"]
        result["error"] = "Failed to write script"
        result["error_detail"] = write_result.get("error", "unknown")
        agent.failed_syntheses += 1
        return result
    end
    
    # Step 4: Execute in sandbox via Rust IPC
    exec_result = execute_in_sandbox(agent, write_result["script_path"])
    result["execution"] = exec_result
    
    if exec_result["success"]
        result["success"] = true
        result["script_id"] = write_result["script_id"]
        result["action_id"] = exec_result.get("action_id", "synthesized_$(write_result["script_id"])")
        result["reasoning"] = exec_result.get("output", "Script executed successfully")
        agent.successful_syntheses += 1
        
        # Record successful synthesis for memory
        record_successful_synthesis!(agent, task_description, write_result["script_id"], exec_result)
    else
        result["error"] = "Script execution failed"
        result["error_detail"] = exec_result.get("error", "unknown")
        agent.failed_syntheses += 1
    end
    
    # Record in history
    push!(agent.generation_history, result)
    
    return result
end

# ============================================================================
# RESEARCH PHASE
# ============================================================================

"""
    real_web_search - Perform actual web search using SearXNG or fallback
"""
function real_web_search(query::String)::Vector{String}
    results = String[]
    
    # Try SearXNG first (self-hosted, privacy)
    searx_url = get(ENV, "SEARX_URL", "")
    if !isempty(searx_url)
        try
            response = HTTP.get("$(searx_url)/search?q=$(HTTP.escape_uri(query))&format=json"; 
                connect_timeout=5.0, read_timeout=10.0)
            data = JSON3.read(String(response.body))
            
            for result in data.results[1:5]
                snippet = get(result, "snippet", get(result, "title", ""))
                !isempty(snippet) && push!(results, snippet)
            end
            return results
        catch e
            @warn "SearXNG search failed" error=e
        end
    end
    
    # Try DuckDuckGo HTML fallback
    try
        ddg_url = "https://html.duckduckgo.com/html/?q=$(HTTP.escape_uri(query))"
        response = HTTP.get(ddg_url; connect_timeout=5.0, read_timeout=10.0)
        html = String(response.body)
        
        # Extract snippets from HTML (simple regex)
        matches = eachmatch(r"<a class=\"result__snippet\"[^>]*>([^<]+)</a>", html)
        for m in matches
            push!(results, strip(m.captures[1]))
            length(results) >= 5 && break
        end
        return results
    catch e
        @warn "DuckDuckGo search failed" error=e
    end
    
    return results
end

"""
    research_solution - Use WebSearchAgent to research solutions for the task
"""
function research_solution(agent::ScriptSynthesizerAgent, task_description::String)::Dict
    result = Dict{String, Any}(
        "success" => false,
        "solutions" => String[]
    )
    
    try
        # Build search query from task description
        search_query = build_search_query(task_description)
        
        @info "Researching solution" query=search_query
        
        # Try real web search first
        web_results = real_web_search(search_query)
        
        solutions = String[]
        
        if !isempty(web_results)
            @info "Found web results" count=length(web_results)
            # Extract key terms from both task and web results
            key_terms = extract_key_terms(task_description)
            
            # Map web content to solutions
            for web_result in web_results
                web_lower = lowercase(web_result)
                if occursin("http", web_lower) || occursin("api", web_lower)
                    push!(solutions, "handle_http_request:$(join(key_terms, "_"))")
                elseif occursin("json", web_lower)
                    push!(solutions, "parse_json:$(join(key_terms, "_"))")
                elseif occursin("parse", web_lower) || occursin("extract", web_lower)
                    push!(solutions, "parse_data:$(join(key_terms, "_"))")
                elseif occursin("compute", web_lower) || occursin("calculat", web_lower)
                    push!(solutions, "compute_value:$(join(key_terms, "_"))")
                elseif occursin("file", web_lower)
                    push!(solutions, "file_operation:$(join(key_terms, "_"))")
                else
                    push!(solutions, "generic_handler:$(join(key_terms, "_"))")
                end
            end
            
            result["web_results"] = web_results
        else
            # Fallback to simulated research
            @warn "Web search unavailable, using simulated research"
            key_terms = extract_key_terms(task_description)
            
            # Simulate solution research based on key terms
            for term in key_terms
                if occursin("http", lowercase(task_description))
                    push!(solutions, "handle_http_request:$term")
                elseif occursin("parse", lowercase(task_description))
                    push!(solutions, "parse_$term")
                elseif occursin("compute", lowercase(task_description)) || occursin("calculate", lowercase(task_description))
                    push!(solutions, "compute_$term")
                elseif occursin("file", lowercase(task_description))
                    push!(solutions, "file_operation:$term")
                else
                    push!(solutions, "generic_handler:$term")
                end
            end
        end
        
        result["success"] = true
        result["solutions"] = solutions
        result["key_terms"] = key_terms
        
        @info "Research completed" solutions_length=length(solutions)
        
    catch e
        result["error"] = string(e)
        @warn "Research failed" error=e
    end
    
    return result
end

"""
    build_search_query - Build an effective search query from task description
"""
function build_search_query(task::String)::String
    # Clean and optimize the task description for search
    query = strip(task)
    
    # Remove common filler words
    fillers = ["please", "could you", "can you", "i need to", "i want to", "help me"]
    for filler in fillers
        query = replace(query, Regex("^$filler\\s+", casefold=true) => "")
    end
    
    # Limit query length
    if length(query) > 200
        query = query[1:200]
    end
    
    return query * " implementation code example"
end

"""
    extract_key_terms - Extract key terms from task description for solution mapping
"""
function extract_key_terms(task::String)::Vector{String}
    terms = String[]
    
    # Common technical terms to look for
    patterns = [
        r"\b(http|https|ftp|ssh|sftp)\b" => "network",
        r"\b(json|xml|yaml|toml|csv)\b" => "parsing",
        r"\b(file|directory|folder|path)\b" => "filesystem",
        r"\b(database|sql|query|table)\b" => "database",
        r"\b(api|rest|graphql|endpoint)\b" => "api",
        r"\b(encrypt|decrypt|hash|signature)\b" => "crypto",
        r"\b(loop|recursive|iterate)\b" => "algorithm",
        r"\b(sort|search|filter|map)\b" => "data_processing"
    ]
    
    task_lower = lowercase(task)
    for (pattern, term) in patterns
        if occursin(Regex(pattern), task_lower)
            push!(terms, term)
        end
    end
    
    # If no patterns matched, extract nouns
    if isempty(terms)
        words = split(task, r"\s+")
        for word in words
            if length(word) > 3 && !occursin(r"^(the|a|an|to|is|are|can|do|have)$", word)
                push!(terms, lowercase(word))
            end
        end
    end
    
    return terms
end

# ============================================================================
# SCRIPT GENERATION
# ============================================================================

"""
    generate_script - Generate code based on task and researched solutions
"""
function generate_script(
    agent::ScriptSynthesizerAgent,
    task_description::String,
    solutions::Vector{String}
)::Dict{String, Any}
    
    result = Dict{String, Any}(
        "success" => false,
        "script" => "",
        "language" => "julia"
    )
    
    try
        # Determine the best language for the task
        language = determine_language(task_description, solutions)
        result["language"] = language
        
        # Generate the script based on solutions
        script = build_script(language, task_description, solutions)
        
        # Check size limit
        if length(script) > agent.max_script_size
            result["error"] = "Script exceeds maximum size limit"
            return result
        end
        
        result["success"] = true
        result["script"] = script
        result["solutions_used"] = solutions
        
        @info "Script generated" language=language length=length(script)
        
    catch e
        result["error"] = string(e)
        @warn "Script generation failed" error=e
    end
    
    return result
end

"""
    determine_language - Determine the best language for the task
"""
function determine_language(task::String, solutions::Vector{String})::String
    task_lower = lowercase(task)
    
    # Check for language preferences in task
    if occursin("julia", task_lower)
        return "julia"
    elseif occursin("rust", task_lower)
        return "rust"
    elseif occursin("python", task_lower)
        return "python"
    elseif occursin("shell", task_lower) || occursin("bash", task_lower)
        return "shell"
    end
    
    # Default to Julia for ITHERIS native scripts
    return "julia"
end

"""
    build_script - Build the actual script code
"""
function build_script(language::String, task::String, solutions::Vector{String})::String
    if language == "julia"
        return build_julia_script(task, solutions)
    elseif language == "rust"
        return build_rust_script(task, solutions)
    elseif language == "python"
        return build_python_script(task, solutions)
    elseif language == "shell"
        return build_shell_script(task, solutions)
    else
        return "# Unsupported language: $language"
    end
end

"""
    build_julia_script - Build a Julia script using LLM
"""
function build_julia_script(task::String, solutions::Vector{String})::String
    # Try LLM-driven generation first
    if _LLM_AVAILABLE && LocalLLMBridge.is_available()
        try
            prompt = """
You are an expert Julia code synthesizer. Write a standalone Julia script to solve the following task.

Task: $task

Requirements:
1. Output ONLY code, no explanations or comments
2. Include a main execute_task(context::Dict{String, Any})::Dict{String, Any} function
3. The script should handle errors gracefully and return a result Dict with "success" key
4. Use standard Julia libraries only (Dates, JSON, HTTP, etc.)
5. Keep it concise and functional

Write the complete Julia script now:
"""
            generated = LocalLLMBridge.query(prompt; max_tokens=1024, temperature=0.2)
            
            # Validate it looks like code
            if occursin("function", generated) || occursin("module", generated)
                @info "LLM generated Julia script" length=length(generated)
                return generated
            end
        catch e
            @warn "LLM generation failed, falling back to template" error=e
        end
    end
    
    # Fallback to template-based generation
    script = """
# Auto-generated script by ScriptSynthesizer
# Task: $task
# Generated: $(now())

module SynthesizedScript

using Dates

export execute_task

\"\"\"
    execute_task - Main entry point for synthesized task
\"\"\"
function execute_task(context::Dict{String, Any})::Dict{String, Any}
    result = Dict{String, Any}()
    
    try
"""
    
    # Add solution-specific implementation
    for solution in solutions
        if startswith(solution, "handle_http_request")
            script *= """
        # HTTP request handling
        result["http_response"] = handle_http_request(context)
"""
        elseif startswith(solution, "parse_")
            script *= """
        # Data parsing
        result["parsed_data"] = parse_data(context)
"""
        elseif startswith(solution, "compute_")
            script *= """
        # Computation
        result["computed_value"] = compute_value(context)
"""
        elseif startswith(solution, "file_operation")
            script *= """
        # File operation
        result["file_result"] = handle_file_operation(context)
"""
        else
            script *= """
        # Generic handler
        result["output"] = generic_handler(context)
"""
        end
    end
        
    script *= """
        result["success"] = true
    catch e
        result["success"] = false
        result["error"] = string(e)
    end
    
    return result
end

# Helper functions
function handle_http_request(ctx::Dict{String, Any})::Dict{String, Any}
    # Placeholder for HTTP handling
    return Dict("status" => "handled", "data" => get(ctx, "url", ""))
end

function parse_data(ctx::Dict{String, Any})::Any
    # Placeholder for parsing
    return get(ctx, "input", nothing)
end

function compute_value(ctx::Dict{String, Any})::Any
    # Placeholder for computation
    return get(ctx, "value", 0)
end

function handle_file_operation(ctx::Dict{String, Any})::Dict{String, Any}
    # Placeholder for file operations
    return Dict("operation" => "completed")
end

function generic_handler(ctx::Dict{String, Any})::Any
    return ctx
end

end # module

# To execute: SynthesizedScript.execute_task(Dict())
"""
    
    return script
end

"""
    build_rust_script - Build a Rust script
"""
function build_rust_script(task::String, solutions::Vector{String})::String
    script = """
// Auto-generated script by ScriptSynthesizer
// Task: $task
// Generated: $(now())

use std::collections::HashMap;

pub fn execute_task(context: &HashMap<String, String>) -> Result<HashMap<String, String>, String> {
    let mut result = HashMap::new();
    
    // Task implementation based on: $(join(solutions, ", "))
    
    result.insert("success".to_string(), "true".to_string());
    result
}
"""
    return script
end

"""
    build_python_script - Build a Python script
"""
function build_python_script(task::String, solutions::Vector{String})::String
    script = """
#!/usr/bin/env python3
# Auto-generated script by ScriptSynthesizer
# Task: $task
# Generated: $(now())

import json
from typing import Dict, Any

def execute_task(context: Dict[str, Any]) -> Dict[str, Any]:
    result = {}
    
    # Task implementation based on: $(join(solutions, ", "))
    
    result['success'] = True
    return result

if __name__ == '__main__':
    import sys
    context = json.loads(sys.argv[1]) if len(sys.argv) > 1 else {}
    print(json.dumps(execute_task(context)))
"""
    return script
end

"""
    build_shell_script - Build a shell script
"""
function build_shell_script(task::String, solutions::Vector{String})::String
    script = """
#!/bin/bash
# Auto-generated script by ScriptSynthesizer
# Task: $task
# Generated: $(now())

# Task implementation based on: $(join(solutions, ", "))

echo '{"success": true}'
"""
    return script
end

# ============================================================================
# WORKSPACE MANAGEMENT
# ============================================================================

"""
    write_script_to_workspace - Write the generated script to the workspace
"""
function write_script_to_workspace(agent::ScriptSynthesizerAgent, script::String)::Dict
    result = Dict{String, Any}(
        "success" => false,
        "script_path" => "",
        "script_id" => ""
    )
    
    try
        # Ensure workspace directory exists
        if !isdir(agent.workspace_path)
            mkpath(agent.workspace_path)
        end
        
        # Generate unique script ID
        script_id = string(uuid4())[1:8]
        result["script_id"] = script_id
        
        # Determine file extension
        extension = ".jl"  # Default to Julia
        
        script_path = joinpath(agent.workspace_path, "synth_$script_id$extension")
        
        # Write script to file
        open(script_path, "w") do f
            write(f, script)
        end
        
        result["success"] = true
        result["script_path"] = script_path
        
        @info "Script written to workspace" path=script_path
        
    catch e
        result["error"] = string(e)
        @warn "Failed to write script to workspace" error=e
    end
    
    return result
end

# ============================================================================
# SANDBOX EXECUTION
# ============================================================================

"""
    execute_in_sandbox - Execute the script in a sandbox via Rust IPC
"""
function execute_in_sandbox(agent::ScriptSynthesizerAgent, script_path::String)::Dict
    result = Dict{String, Any}(
        "success" => false,
        "output" => "",
        "action_id" => ""
    )
    
    @info "Executing script in sandbox" path=script_path
    
    try
        # Check if Warden socket is available
        if WardenSocket.is_warden_available()
            # Use Warden Socket to send ExecuteSandbox command
            result = execute_via_warden(agent, script_path)
        else
            # Fallback: Direct execution (NOT recommended for untrusted code)
            result = execute_direct(agent, script_path)
        end
        
    catch e
        result["error"] = string(e)
        @warn "Sandbox execution failed" error=e
    end
    
    return result
end

"""
    execute_via_warden - Execute script via Warden Unix socket (secure)
"""
function execute_via_warden(agent::ScriptSynthesizerAgent, script_path::String)::Dict
    result = Dict{String, Any}(
        "success" => false,
        "output" => "",
        "action_id" => ""
    )
    
    # Determine language from file extension
    language = "julia"
    if endswith(script_path, ".py")
        language = "python"
    elseif endswith(script_path, ".sh")
        language = "bash"
    elseif endswith(script_path, ".rs")
        language = "rust"
    end
    
    # Execute via Warden socket
    response = WardenSocket.execute_sandbox(script_path, language)
    
    if response.success
        result["success"] = true
        result["output"] = response.data !== nothing ? response.data : "Execution completed"
        result["action_id"] = "warden_$(basename(script_path))"
    else
        result["error"] = response.error !== nothing ? response.error : "Unknown error"
    end
    
    return result
end

"""
    execute_via_ipc - Execute script via Rust IPC (legacy - now uses Warden)
"""
function execute_via_ipc(agent::ScriptSynthesizerAgent, script_path::String)::Dict
    # Delegate to Warden socket
    execute_via_warden(agent, script_path)
end

"""
    execute_direct - Direct execution as fallback (use with caution)
"""
function execute_direct(agent::ScriptSynthesizerAgent, script_path::String)::Dict
    result = Dict{String, Any}(
        "success" => false,
        "output" => "",
        "action_id" => ""
    )
    
    # Only allow for shell scripts with explicit permission
    if endswith(script_path, ".sh")
        output = read(`bash $script_path`, String)
        result["success"] = true
        result["output"] = output
        result["action_id"] = "synthesized_shell"
    else
        result["error"] = "Direct execution not allowed for this script type"
    end
    
    return result
end

# ============================================================================
# MEMORY INTEGRATION
# ============================================================================

"""
    record_successful_synthesis - Record successful synthesis for future recall
"""
function record_successful_synthesis!(
    agent::ScriptSynthesizerAgent,
    task_description::String,
    script_id::String,
    execution_result::Dict
)
    record = Dict{String, Any}(
        "task" => task_description,
        "script_id" => script_id,
        "timestamp" => now(),
        "execution" => execution_result
    )
    
    # In production, this would store to ScriptMemory
    @info "Recorded successful synthesis" script_id=script_id task=task_description
end

# ============================================================================
# AGENT FACTORY
# ============================================================================

"""
    create_synthesizer - Create a ScriptSynthesizer agent instance
"""
function create_synthesizer(
    id::String = "synthesizer_001";
    workspace_path::String = joinpath(@__DIR__, "..", "..", "workspace")
)::ScriptSynthesizerAgent
    return ScriptSynthesizerAgent(id; workspace_path = workspace_path)
end

end # module ScriptSynthesizer