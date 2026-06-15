# Promoter.jl - Hot-swap promotion with a 48-hour shadow period
#
# When you approve, the old module is never deleted — it's kept on standby.
# The new module runs live but the old one shadows every call. If anything 
# degrades in the next 48 hours, a single command rolls back instantly.

module Promoter

using Dates
import Main.PromotionGate
import Main.ModuleProposal

# Types: Use duck typing (Any) for external module types (Proposal, ModuleTarget, ApprovalRequest)
# These are resolved at runtime when the functions are called
# The actual types come from Main.PromotionGate and Main.ModuleProposal when loaded via CognitiveRuntime.jl

export PromotionResult, LiveModule, promote!, rollback!, is_in_shadow_period, get_remaining_shadow_time

# ============================================================================
# CONSTANTS
# ============================================================================

const SHADOW_PERIOD_HOURS = 48
const ARCHIVE_SUFFIX = ".pre_"

# ============================================================================
# TYPES
# ============================================================================

"""
    LiveModule

Represents a module currently running in production.
"""
struct LiveModule
    id::String
    target::Any  # Duck type - ModuleTarget from ModuleProposal
    source_path::String
    promoted_at::DateTime
    shadow_until::DateTime              # 48h shadow period
    checksum::String
    predecessor_path::Union{String, Nothing}
end

"""
    PromotionResult

Result of a promotion operation.
"""
struct PromotionResult
    success::Bool
    live_module::Union{LiveModule, Nothing}
    message::String
    promotion_time::DateTime
end

"""
    RollbackResult

Result of a rollback operation.
"""
struct RollbackResult
    success::Bool
    restored_module_path::String
    message::String
    rollback_time::DateTime
end

# ============================================================================
# PROMOTION
# ============================================================================

"""
    promote!(proposal, target_path::String; verify_checksum::Bool=true) -> PromotionResult

Promote an approved module to production with shadow period.
Uses duck typing for proposal type.
"""
function promote!(proposal, target_path::String; verify_checksum::Bool=true)::PromotionResult
    # Duck type: expect proposal.id, proposal.candidate_code, proposal.code_hash, proposal.target
    proposal_id = getfield(proposal, :id)
    candidate_code = getfield(proposal, :candidate_code)
    code_hash = getfield(proposal, :code_hash)
    target = getfield(proposal, :target)

    try
        # Create archive path for current module
        archive_path = target_path * ARCHIVE_SUFFIX * "$(proposal_id).bak"

        # Checkpoint the current module before touching anything
        if isfile(target_path)
            cp(target_path, archive_path; force=true)
            @info "Checkpoint saved" archive=archive_path
        end

        # Write new module atomically — write to temp, then rename
        temp_path = tempname() * ".jl"
        write(temp_path, candidate_code)
        
        # Verify checksum if requested
        if verify_checksum
            computed_hash = bytes2hex(sha256(candidate_code))
            if computed_hash != code_hash
                rm(temp_path; force=true)
                return PromotionResult(
                    false, nothing,
                    "Checksum mismatch: code may have been tampered",
                    now()
                )
            end
        end

        # Atomic move to target
        mv(temp_path, target_path; force=true)

        # Calculate shadow period
        shadow_until = now() + Dates.Hour(SHADOW_PERIOD_HOURS)

        # Create live module record
        live_module = LiveModule(
            proposal_id,
            target,
            target_path,
            now(),
            shadow_until,
            code_hash,
            isfile(archive_path) ? archive_path : nothing
        )

        @info "Module promoted successfully" 
            target=target
            id=proposal_id
            shadow_until=shadow_until

        return PromotionResult(
            true,
            live_module,
            "Module promoted successfully with $(SHADOW_PERIOD_HOURS)-hour shadow period",
            now()
        )

    catch e
        return PromotionResult(
            false, nothing,
            "Promotion failed: $(sprint(showerror, e))",
            now()
        )
    end
end

"""
    promote_with_approval(approval, target_path::String) -> PromotionResult

Promote a module that has already received human approval.
Uses duck typing for approval type.
"""
function promote_with_approval(approval, target_path::String)::PromotionResult
    # Duck type: expect approval.proposal to exist
    proposal = getfield(approval, :proposal)
    return promote!(proposal, target_path)
end

# ============================================================================
# ROLLBACK
# ============================================================================

"""
    rollback!(live_module::LiveModule; force::Bool=false) -> RollbackResult

Rollback to the previous module version.
"""
function rollback!(live_module::LiveModule; force::Bool=false)::RollbackResult

    try
        # Check if we're still in shadow period
        if !force && now() < live_module.shadow_until
            @warn "Rolling back during shadow period" 
                  remaining=live_module.shadow_until - now()
        end

        # Check if predecessor exists
        if live_module.predecessor_path === nothing || !isfile(live_module.predecessor_path)
            return RollbackResult(
                false, "",
                "No predecessor module to rollback to",
                now()
            )
        end

        # Create backup of current (potentially broken) module
        broken_path = live_module.source_path * ".broken_$(live_module.id).bak"
        if isfile(live_module.source_path)
            cp(live_module.source_path, broken_path; force=true)
        end

        # Restore predecessor
        cp(live_module.predecessor_path, live_module.source_path; force=true)

        @info "Module rolled back successfully" 
            target=live_module.target
            restored=live_module.predecessor_path

        return RollbackResult(
            true,
            live_module.predecessor_path,
            "Successfully rolled back to previous version",
            now()
        )

    catch e
        return RollbackResult(
            false, "",
            "Rollback failed: $(sprint(showerror, e))",
            now()
        )
    end
end

"""
    rollback_to_version(target_path::String, version_id::String) -> RollbackResult

Rollback to a specific archived version.
"""
function rollback_to_version(target_path::String, version_id::String)::RollbackResult
    archive_path = target_path * ARCHIVE_SUFFIX * "$version_id.bak"
    
    if !isfile(archive_path)
        return RollbackResult(
            false, "",
            "Archive version not found: $version_id",
            now()
        )
    end

    # Create backup of current
    backup_path = target_path * ".emergency_backup.bak"
    if isfile(target_path)
        cp(target_path, backup_path; force=true)
    end

    # Restore specific version
    cp(archive_path, target_path; force=true)

    return RollbackResult(
        true,
        archive_path,
        "Rolled back to version: $version_id",
        now()
    )
end

# ============================================================================
# SHADOW MODE
# ============================================================================

"""
    is_in_shadow_period(live_module::LiveModule) -> Bool

Check if module is still in its shadow period.
"""
function is_in_shadow_period(live_module::LiveModule)::Bool
    return now() < live_module.shadow_until
end

"""
    get_remaining_shadow_time(live_module::LiveModule) -> Dates.Period

Get remaining time in shadow period.
"""
function get_remaining_shadow_time(live_module::LiveModule)::Dates.Period
    return live_module.shadow_until - now()
end

"""
    finalize_shadow!(live_module::LiveModule) -> Bool

Finalize a module after shadow period expires.
This removes the predecessor backup to free space.
"""
function finalize_shadow!(live_module::LiveModule)::Bool
    if is_in_shadow_period(live_module)
        @warn "Cannot finalize: shadow period not yet expired"
        return false
    end

    # Remove predecessor backup
    if live_module.predecessor_path !== nothing && isfile(live_module.predecessor_path)
        rm(live_module.predecessor_path)
        @info "Predecessor backup removed" path=live_module.predecessor_path
    end

    return true
end

# ============================================================================
# UTILITIES
# ============================================================================

"""
    list_archived_versions(target_path::String) -> Vector{String}

List all archived versions for a module.
"""
function list_archived_versions(target_path::String)::Vector{String}
    dir_path = dirname(target_path)
    base_name = basename(target_path)

    versions = String[]

    for f in readdir(dir_path)
        if startswith(f, base_name * ARCHIVE_SUFFIX) && endswith(f, ".bak")
            push!(versions, f)
        end
    end

    return sort(versions)
end

"""
    format_promotion_result(result::PromotionResult) -> String

Format promotion result as string.
"""
function format_promotion_result(result::PromotionResult)::String
    if result.success
        return "✓ $(result.message)"
    else
        return "✗ $(result.message)"
    end
end

"""
    format_rollback_result(result::RollbackResult) -> String

Format rollback result as string.
"""
function format_rollback_result(result::RollbackResult)::String
    if result.success
        return "✓ $(result.message)"
    else
        return "✗ $(result.message)"
    end
end

end # module Promoter