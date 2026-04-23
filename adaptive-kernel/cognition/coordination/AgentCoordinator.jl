module AgentCoordinator

using LinearAlgebra
using Statistics
using Random
using JSON
using Dates

export CoordinationCapability, Agent, AgentRole, TaskAssignment, create_agent, assign_task, coordinate_agents

# ============================================================================
# Data Structures
# ============================================================================

@enum AgentRole begin
    ROLE_LEADER      # Coordinates other agents
    ROLE_WORKER      # Executes tasks
    ROLE_SPECIALIST  # Has specific expertise
    ROLE_OBSERVER    # Monitors and reports
end

@enum AgentStatus begin
    AGENT_IDLE
    AGENT_WORKING
    AGENT_BUSY
    AGENT_OFFLINE
end

struct Agent
    id::String
    name::String
    role::AgentRole
    capabilities::Vector{String}
    status::AgentStatus
    current_task::Union{String,Nothing}
    performance_score::Float32  # 0.0 to 1.0
    specialization::String  # Area of expertise
end

struct TaskAssignment
    task_id::String
    task_description::String
    assigned_agent::String
    priority::Int
    assigned_at::DateTime
    deadline::Union{DateTime,Nothing}
    dependencies::Vector{String}  # Other task IDs that must complete first
    status::String  # "pending", "in_progress", "completed", "failed"
end

struct CoordinationMessage
    from_agent::String
    to_agent::String
    message_type::String  # "request", "response", "broadcast", "update"
    content::Dict{String,Any}
    timestamp::DateTime
end

mutable struct CoordinationCapability
    # Registered agents
    agents::Dict{String,Agent}
    
    # Active task assignments
    assignments::Dict{String,TaskAssignment}
    
    # Message history
    messages::Vector{CoordinationMessage}
    
    # Coordination state
    leader_id::Union{String,Nothing}
    shared_context::Dict{String,Any}
    
    # Performance tracking
    task_history::Vector{Dict{String,Any}}
    
    # Configuration
    max_agents::Int
    task_timeout::Int  # seconds
    
    # Statistics
    tasks_coordinated::Int
    tasks_completed::Int
    tasks_failed::Int
    
    function CoordinationCapability(max_agents::Int=10)
        return new(
            Dict{String,Agent}(),
            Dict{String,TaskAssignment}(),
            CoordinationMessage[],
            nothing,
            Dict{String,Any}(),
            Dict{String,Any}[],
            max_agents,
            300,  # 5 minute timeout
            0,
            0,
            0
        )
    end
end

# ============================================================================
# Agent Management
# ============================================================================

function create_agent(coord::CoordinationCapability, name::String, role::AgentRole,
                     capabilities::Vector{String}, specialization::String="")::Agent
    agent_id = "agent_$(name)_$(Dates.now())"
    
    agent = Agent(
        agent_id,
        name,
        role,
        capabilities,
        AGENT_IDLE,
        nothing,
        0.8f0,  # Default performance
        specialization
    )
    
    coord.agents[agent_id] = agent
    
    # If first agent or explicitly set as leader, make leader
    if coord.leader_id === nothing || role == ROLE_LEADER
        coord.leader_id = agent_id
        println("👑 Agent '$name' is now the leader")
    end
    
    println("🤖 Agent registered: $name (ID: $agent_id)")
    println("   Role: $(String(Symbol(role)))")
    println("   Capabilities: $(join(capabilities, ", "))")
    
    return agent
end

function remove_agent(coord::CoordinationCapability, agent_id::String)
    if haskey(coord.agents, agent_id)
        agent = coord.agents[agent_id]
        println("🗑️  Agent removed: $(agent.name)")
        delete!(coord.agents, agent_id)
        
        # If leader was removed, elect new leader
        if coord.leader_id == agent_id && !isempty(coord.agents)
            coord.leader_id = first(keys(coord.agents))
            new_leader = coord.agents[coord.leader_id]
            println("👑 New leader elected: $(new_leader.name)")
        end
    end
end

function get_available_agents(coord::CoordinationCapability)::Vector{Agent}
    return [agent for agent in values(coord.agents) 
            if agent.status == AGENT_IDLE || agent.status == AGENT_WORKING]
end

# ============================================================================
# Task Assignment
# ============================================================================

function assign_task(coord::CoordinationCapability, task_description::String;
                     priority::Int=5, deadline::Union{DateTime,Nothing}=nothing,
                     required_capabilities::Vector{String}=String[],
                     dependencies::Vector{String}=String[])::TaskAssignment
    
    coord.tasks_coordinated += 1
    task_id = "task_$(coord.tasks_coordinated)_$(Dates.now())"
    
    # Find best agent for the task
    best_agent = select_best_agent(coord, required_capabilities)
    
    if best_agent === nothing
        println("⚠️  No suitable agent found for task: $task_description")
        # Create assignment anyway for manual assignment later
        best_agent_id = "unassigned"
    else
        best_agent_id = best_agent.id
        
        # Update agent status
        updated_agent = Agent(
            best_agent.id, best_agent.name, best_agent.role, best_agent.capabilities,
            AGENT_WORKING, task_id, best_agent.performance_score, best_agent.specialization
        )
        coord.agents[best_agent_id] = updated_agent
        
        println("📋 Task assigned: $(task_description[1:min(50, end)])...")
        println("   To: $(best_agent.name)")
        println("   Priority: $priority")
    end
    
    assignment = TaskAssignment(
        task_id,
        task_description,
        best_agent_id,
        priority,
        now(),
        deadline,
        dependencies,
        best_agent_id == "unassigned" ? "pending" : "in_progress"
    )
    
    coord.assignments[task_id] = assignment
    
    return assignment
end

function select_best_agent(coord::CoordinationCapability, 
                          required_capabilities::Vector{String})::Union{Agent,Nothing}
    candidates = Agent[]
    
    for agent in values(coord.agents)
        # Check if agent has required capabilities
        has_capabilities = all(cap -> cap in agent.capabilities, required_capabilities)
        is_available = agent.status == AGENT_IDLE || agent.status == AGENT_WORKING
        
        if has_capabilities && is_available
            push!(candidates, agent)
        end
    end
    
    if isempty(candidates)
        return nothing
    end
    
    # Score candidates based on performance and specialization
    best_score = -1.0f0
    best_agent = candidates[1]
    
    for agent in candidates
        score = agent.performance_score
        
        # Bonus for specialization match
        if !isempty(agent.specialization) && any(c -> occursin(agent.specialization, c), required_capabilities)
            score += 0.1f0
        end
        
        # Bonus for being idle
        if agent.status == AGENT_IDLE
            score += 0.05f0
        end
        
        if score > best_score
            best_score = score
            best_agent = agent
        end
    end
    
    return best_agent
end

function update_task_status(coord::CoordinationCapability, task_id::String, status::String)
    if haskey(coord.assignments, task_id)
        assignment = coord.assignments[task_id]
        
        # Update assignment status
        coord.assignments[task_id] = TaskAssignment(
            assignment.task_id,
            assignment.task_description,
            assignment.assigned_agent,
            assignment.priority,
            assignment.assigned_at,
            assignment.deadline,
            assignment.dependencies,
            status
        )
        
        # Update agent status
        if status == "completed" || status == "failed"
            if haskey(coord.agents, assignment.assigned_agent)
                agent = coord.agents[assignment.assigned_agent]
                updated_agent = Agent(
                    agent.id, agent.name, agent.role, agent.capabilities,
                    AGENT_IDLE, nothing, agent.performance_score, agent.specialization
                )
                coord.agents[assignment.assigned_agent] = updated_agent
            end
            
            # Update statistics
            if status == "completed"
                coord.tasks_completed += 1
            else
                coord.tasks_failed += 1
            end
        end
        
        println("📊 Task $task_id: $status")
    end
end

# ============================================================================
# Coordination
# ============================================================================

function coordinate_agents(coord::CoordinationCapability, tasks::Vector{String})
    println("\n" * "="^70)
    println("🤖 MULTI-AGENT COORDINATION")
    println("="^70)
    println("   Agents: $(length(coord.agents))")
    println("   Tasks: $(length(tasks))")
    println("   Leader: $(coord.leader_id !== nothing ? coord.agents[coord.leader_id].name : "none")")
    println("="^70)
    
    # Assign tasks to agents
    assignments = TaskAssignment[]
    
    for (i, task) in enumerate(tasks)
        assignment = assign_task(coord, task; priority=i)
        push!(assignments, assignment)
    end
    
    println("\n📋 Assignments:")
    for assignment in assignments
        agent_name = haskey(coord.agents, assignment.assigned_agent) ? 
                     coord.agents[assignment.assigned_agent].name : "unassigned"
        println("   $(assignment.task_id): $agent_name - $(assignment.task_description[1:min(40, end)])...")
    end
    
    return assignments
end

function broadcast_message(coord::CoordinationCapability, from_agent::String, 
                          content::Dict{String,Any})
    message = CoordinationMessage(
        from_agent,
        "all",
        "broadcast",
        content,
        now()
    )
    
    push!(coord.messages, message)
    
    println("📢 Broadcast from $(coord.agents[from_agent].name): $(content.get("message", ""))")
end

function send_message(coord::CoordinationCapability, from_agent::String, 
                     to_agent::String, content::Dict{String,Any})
    message = CoordinationMessage(
        from_agent,
        to_agent,
        "direct",
        content,
        now()
    )
    
    push!(coord.messages, message)
    
    from_name = haskey(coord.agents, from_agent) ? coord.agents[from_agent].name : "unknown"
    to_name = haskey(coord.agents, to_agent) ? coord.agents[to_agent].name : "unknown"
    
    println("💬 $from_name → $to_name: $(content.get("message", ""))")
end

function share_context(coord::CoordinationCapability, key::String, value::Any)
    coord.shared_context[key] = value
    println("🔄 Shared context updated: $key")
end

function get_shared_context(coord::CoordinationCapability, key::String, default=nothing)
    return get(coord.shared_context, key, default)
end

# ============================================================================
# Conflict Resolution
# ============================================================================

function resolve_conflict(coord::CoordinationCapability, conflicting_tasks::Vector{String})::String
    println("⚠️  Conflict detected between tasks: $(join(conflicting_tasks, ", "))")
    
    # Simple resolution: prioritize by task ID (lower = older = higher priority)
    # In real implementation, would use more sophisticated logic
    
    best_task = conflicting_tasks[1]
    highest_priority = -1
    
    for task_id in conflicting_tasks
        if haskey(coord.assignments, task_id)
            assignment = coord.assignments[task_id]
            if assignment.priority > highest_priority
                highest_priority = assignment.priority
                best_task = task_id
            end
        end
    end
    
    println("   Resolution: Prioritize $best_task (priority: $highest_priority)")
    
    return best_task
end

# ============================================================================
# Statistics and Reporting
# ============================================================================

function get_coordination_stats(coord::CoordinationCapability)::Dict{String,Any}
    idle_count = count(a -> a.status == AGENT_IDLE, values(coord.agents))
    working_count = count(a -> a.status == AGENT_WORKING, values(coord.agents))
    
    pending_count = count(a -> a.status == "pending", values(coord.assignments))
    in_progress_count = count(a -> a.status == "in_progress", values(coord.assignments))
    completed_count = count(a -> a.status == "completed", values(coord.assignments))
    
    success_rate = coord.tasks_coordinated > 0 ? 
                   coord.tasks_completed / coord.tasks_coordinated : 0.0
    
    return Dict(
        "agents_total" => length(coord.agents),
        "agents_idle" => idle_count,
        "agents_working" => working_count,
        "tasks_total" => coord.tasks_coordinated,
        "tasks_pending" => pending_count,
        "tasks_in_progress" => in_progress_count,
        "tasks_completed" => completed_count,
        "tasks_failed" => coord.tasks_failed,
        "success_rate" => round(success_rate, digits=3),
        "messages_exchanged" => length(coord.messages),
        "leader" => coord.leader_id !== nothing ? coord.agents[coord.leader_id].name : "none"
    )
end

# ============================================================================
# Utility Functions
# ============================================================================

function format_agent(agent::Agent)::String
    status_str = String(Symbol(agent.status))
    role_str = String(Symbol(agent.role))
    
    lines = [
        "🤖 $(agent.name) (ID: $(agent.id))",
        "   Role: $role_str",
        "   Status: $status_str",
        "   Performance: $(round(agent.performance_score, digits=2))",
        "   Capabilities: $(join(agent.capabilities, ", "))",
    ]
    
    if !isempty(agent.specialization)
        push!(lines, "   Specialization: $(agent.specialization)")
    end
    
    if agent.current_task !== nothing
        push!(lines, "   Current task: $(agent.current_task)")
    end
    
    return join(lines, "\n")
end

function format_assignment(assignment::TaskAssignment)::String
    return "📋 $(assignment.task_id): $(assignment.task_description[1:min(40, end)])... " *
           "[$(assignment.status)] (priority: $(assignment.priority))"
end

end # module
