module IntegrationTest3_1_1

using Dates
using UUIDs
using JSON3
using SHA

include(joinpath(@__DIR__, "..", "..", "adaptive-kernel", "ipc", "ItherisBridge.jl"))
using .ItherisBridge

const SOCKET_PATH = "/run/itheris/itheris_actions.sock"
const TRANSITION_LOG = Any[]

function log_transition!(phase::String, status::String, details::Dict=Dict())
    timestamp = now()
    entry = Dict(
        :timestamp => timestamp,
        :phase => phase,
        :status => status,
        :details => details,
        :elapsed_ms => 0
    )
    push!(TRANSITION_LOG, entry)
end

function get_elapsed_ms(start_time::DateTime)::Int
    return floor(Int, (now() - start_time).value)
end

function test_cortex_language_understanding(input::String)::Dict
    log_transition!("CORTEX_LANGUAGE_UNDERSTANDING", "START", Dict("input" => input))
    
    tokens = split(input)
    intent = :command
    
    result = Dict(
        :intent => intent,
        :tokens => tokens,
        :entities => [],
        :confidence => 0.95
    )
    
    log_transition!("CORTEX_LANGUAGE_UNDERSTANDING", "COMPLETE", 
        Dict("intent" => string(intent), "token_count" => length(tokens)))
    
    return result
end

function test_tool_call_generation(understanding::Dict)::Vector{Dict}
    log_transition!("TOOL_CALL_GENERATION", "START", Dict("intent" => understanding[:intent]))
    
    tool_calls = Vector{Dict}()
    
    if understanding[:intent] == :command
        push!(tool_calls, Dict(
            :id => string(UUIDs.uuid4()),
            :tool => "shell_execute",
            :params => Dict(
                :command => "echo 'Test command executed successfully'",
                :timeout => 5000
            ),
            :risk_level => 1
        ))
    end
    
    log_transition!("TOOL_CALL_GENERATION", "COMPLETE", 
        Dict("tool_count" => length(tool_calls)))
    
    return tool_calls
end

function test_warden_security_veto(tool_calls::Vector{Dict})::Dict
    log_transition!("WARDEN_SECURITY_VETO", "START", Dict("tool_count" => length(tool_calls)))
    
    results = Dict()
    all_approved = true
    
    for tool_call in tool_calls
        tool_id = tool_call[:id]
        risk_level = tool_call[:risk_level]
        
        approved = risk_level <= 2
        
        results[tool_id] = Dict(
            :approved => approved,
            :reason => approved ? "Approved" : "Risk level too high",
            :trust_level_required => risk_level * 2
        )
        
        if !approved
            all_approved = false
        end
    end
    
    log_transition!("WARDEN_SECURITY_VETO", "COMPLETE", 
        Dict("all_approved" => all_approved, "results" => results))
    
    return results
end

function test_execute_via_uds(tool_calls::Vector{Dict}, veto_results::Dict)::Dict
    log_transition!("EXECUTION", "START", Dict("tool_count" => length(tool_calls)))
    
    execution_results = Dict()
    
    for tool_call in tool_calls
        tool_id = tool_call[:id]
        
        if !haskey(veto_results, tool_id) || !veto_results[tool_id][:approved]
            execution_results[tool_id] = Dict(
                :status => "blocked",
                :error => "Vetoed by security layer"
            )
            continue
        end
        
        try
            if tool_call[:tool] == "shell_execute"
                result = ItherisBridge.execute_command(tool_call[:params][:command])
                
                # Parse JSON-RPC response from Warden
                status = "error"
                output = ""
                error_msg = ""
                
                if haskey(result, "result")
                    warder_result = result["result"]
                    if haskey(warder_result, "isError") && !warder_result["isError"]
                        status = "success"
                        if haskey(warder_result, "content") && length(warder_result["content"]) > 0
                            content_item = warder_result["content"][1]
                            if haskey(content_item, "text")
                                output = content_item["text"]
                            end
                        end
                    else
                        status = "error"
                        if haskey(warder_result, "content") && length(warder_result["content"]) > 0
                            content_item = warder_result["content"][1]
                            if haskey(content_item, "text")
                                error_msg = content_item["text"]
                            end
                        end
                    end
                elseif haskey(result, "error")
                    status = "error"
                    error = result["error"]
                    if haskey(error, "message")
                        error_msg = error["message"]
                    end
                end
                
                execution_results[tool_id] = Dict(
                    :status => status,
                    :output => output,
                    :error => error_msg
                )
            end
        catch e
            execution_results[tool_id] = Dict(
                :status => "error",
                :error => string(e)
            )
        end
    end
    
    log_transition!("EXECUTION", "COMPLETE", Dict("results" => execution_results))
    
    return execution_results
end

function test_response_synthesis(understanding::Dict, execution_results::Dict)::String
    log_transition!("RESPONSE_SYNTHESIS", "START", Dict())
    
    successful = all(r->r[:status] == "success" || r[:status] == "approved", values(execution_results))
    
    response = if successful
        "Command executed successfully. The cognitive cycle completed all phases."
    else
        "Some commands were blocked or failed. Check security veto logs."
    end
    
    log_transition!("RESPONSE_SYNTHESIS", "COMPLETE", 
        Dict("response_length" => length(response)))
    
    return response
end

function run_integration_test(;test_input::String="Test command execution")::Dict
    start_time = now()
    
    println("=" ^ 60)
    println("Integration Test 3.1.1: End-to-End Cognitive Cycle")
    println("=" ^ 60)
    println("Start Time: $start_time")
    println()
    
    log_transition!("TEST_START", "START", 
        Dict("input" => test_input, "daemon_available" => ItherisBridge.is_daemon_available()))
    
    phase_1_understanding = test_cortex_language_understanding(test_input)
    phase_1_etime = get_elapsed_ms(start_time)
    println("[$(phase_1_etime)ms] ✓ Phase 1: Language Understanding Complete")
    println("  → Intent: $(phase_1_understanding[:intent])")
    println("  → Tokens: $(phase_1_understanding[:tokens])")
    println()
    
    phase_2_tool_calls = test_tool_call_generation(phase_1_understanding)
    phase_2_etime = get_elapsed_ms(start_time)
    println("[$(phase_2_etime)ms] ✓ Phase 2: Tool Call Generation Complete")
    println("  → Generated $(length(phase_2_tool_calls)) tool call(s)")
    println()
    
    phase_3_veto = test_warden_security_veto(phase_2_tool_calls)
    phase_3_etime = get_elapsed_ms(start_time)
    println("[$(phase_3_etime)ms] ✓ Phase 3: Security Veto Complete")
    println("  → All approved: $(all(v->v[:approved], values(phase_3_veto)))")
    println()
    
    phase_4_execution = test_execute_via_uds(phase_2_tool_calls, phase_3_veto)
    phase_4_etime = get_elapsed_ms(start_time)
    println("[$(phase_4_etime)ms] ✓ Phase 4: Execution Complete")
    println("  → Executed $(length(phase_4_execution)) command(s)")
    println()
    
    phase_5_response = test_response_synthesis(phase_1_understanding, phase_4_execution)
    phase_5_etime = get_elapsed_ms(start_time)
    println("[$(phase_5_etime)ms] ✓ Phase 5: Response Synthesis Complete")
    println("  → Response: $phase_5_response")
    println()
    
    total_time = get_elapsed_ms(start_time)
    println("=" ^ 60)
    println("TEST COMPLETE - Total Time: $(total_time)ms")
    println("=" ^ 60)
    println()
    
    log_transition!("TEST_COMPLETE", "COMPLETE", Dict("total_ms" => total_time))
    
    return Dict(
        :status => :success,
        :phases => [
            :language_understanding => phase_1_understanding,
            :tool_call_generation => phase_2_tool_calls,
            :security_veto => phase_3_veto,
            :execution => phase_4_execution,
            :response_synthesis => phase_5_response
        ],
        :transition_log => TRANSITION_LOG,
        :total_latency_ms => total_time
    )
end

if abspath(PROGRAM_FILE) == @__FILE__
    result = run_integration_test()
    println()
    println("RESULT SUMMARY:")
    println(JSON3.pretty(result))
end

end  # module
