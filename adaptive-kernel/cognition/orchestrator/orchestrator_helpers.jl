# orchestrator_helpers.jl - Helper functions for CognitiveOrchestrator
#
# Supporting functions for the OODA cycle implementation

using Dates

# ============================================================================
# SENSORY PROCESSING HELPERS
# ============================================================================

function calculate_risk_level(plan)::Symbol
    # Determine risk level based on plan steps
    high_risk_keywords = ["shell", "exec", "write", "delete", "format"]
    
    for step in get(plan, :steps, [])
        action = lowercase(string(get(step, :action, "")))
        for keyword in high_risk_keywords
            if occursin(keyword, action)
                return :high
            end
        end
    end
    
    return :low
end

function merge_goals(existing::Vector, new_goals::Vector)::Vector
    result = copy(existing)
    
    for new_goal in new_goals
        is_duplicate = false
        for existing_goal in existing
            if get(existing_goal, :description, "") == get(new_goal, :description, "")
                is_duplicate = true
                break
            end
        end
        
        if !is_duplicate
            push!(result, new_goal)
        end
    end
    
    # Limit total goals
    if length(result) > 20
        result = result[1:20]
    end
    
    return result
end

function prioritize_goals!(goals::Vector)
    sort!(goals, by=g -> get(g, :priority, 0.0), rev=true)
end

function update_goal_memory!(state, plan, result)
    for (i, goal) in enumerate(state.active_goals)
        if get(goal, :id, "") == get(plan, :goal_id, "")
            if result["success"]
                goal.status = :completed
                goal.progress = 1.0
            else
                goal.attempts += 1
                if goal.attempts >= 3
                    goal.status = :failed
                end
            end
            goal.last_attempt = now()
            state.active_goals[i] = goal
            break
        end
    end
end
