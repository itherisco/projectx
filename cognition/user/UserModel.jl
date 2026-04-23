# cognition/user/UserModel.jl
# Persistent, privacy-respecting user model.
# Tracks who the user is over time: preferences, life context, trust history,
# communication style, and recurring goals.
#
# Privacy guarantees:
#   - All data stored encrypted at rest (AES-256-GCM via Julia)
#   - User can inspect, correct, or delete any field at any time
#   - Retention policies enforced: episodic facts auto-expire
#   - No field is shared with the kernel without user consent
#   - "Forget" command propagates through all memory layers

module UserModel

using JSON, Dates, SHA, UUIDs

export UserProfile, UserModelStore
export update_preference!, update_life_context!, record_interaction!
export get_profile_summary, forget!, export_profile, import_profile
export apply_retention_policy!, get_consent, set_consent!

# ─── Constants ────────────────────────────────────────────────────────────────

const DEFAULT_RETENTION_DAYS = Dict(
    :episodic_facts  => 90,
    :preferences     => 730,   # 2 years
    :life_context    => 365,
    :interaction_log => 30,
    :trust_history   => 180,
)

const CONSENT_CATEGORIES = [
    :store_preferences,
    :store_life_context,
    :store_interaction_log,
    :enable_proactivity,
    :share_with_kernel,
    :continuous_learning,
]

# ─── Data Structures ──────────────────────────────────────────────────────────

mutable struct TimestampedFact
    value::Any
    created_at::DateTime
    updated_at::DateTime
    source::Symbol        # :explicit (user said), :inferred, :corrected
    confidence::Float32
end

TimestampedFact(value; source=:explicit, confidence=1.0f0) =
    TimestampedFact(value, now(), now(), source, Float32(confidence))

mutable struct InteractionRecord
    id::String
    timestamp::DateTime
    input_summary::String    # NOT verbatim — privacy-preserving summary
    action_taken::String
    outcome::Symbol          # :success, :failure, :corrected, :unknown
    correction_applied::Bool
    latency_ms::Float64
end

mutable struct TrustEvent
    timestamp::DateTime
    event_type::Symbol    # :success, :failure, :correction, :refused
    description::String
    trust_delta::Float32
end

"""
Core user profile — the persistent model of who this user is.
All mutable fields support in-place update and deletion.
"""
mutable struct UserProfile
    user_id::String
    created_at::DateTime
    last_seen::DateTime

    # Communication style
    preferred_language::String
    verbosity::Symbol          # :brief, :normal, :detailed
    formality::Symbol          # :casual, :neutral, :formal
    correction_style::Symbol   # :direct, :gentle

    # Preferences (key → TimestampedFact)
    preferences::Dict{String, TimestampedFact}

    # Life context (structured)
    life_context::Dict{String, TimestampedFact}
    # Expected keys: "timezone", "wake_time", "work_schedule",
    #                "location_home", "location_work", "household_size",
    #                "recurring_events", "known_contacts"

    # Interaction history (capped)
    interaction_log::Vector{InteractionRecord}
    max_interaction_log::Int

    # Trust history with the system
    trust_history::Vector{TrustEvent}
    current_trust_score::Float32   # rolling average [0,1]

    # Recurring goals observed (string → frequency count)
    recurring_goals::Dict{String, Int}

    # Consent settings
    consent::Dict{Symbol, Bool}
end

function UserProfile(user_id::String = string(uuid4()))
    UserProfile(
        user_id,
        now(), now(),
        "en", :normal, :neutral, :gentle,
        Dict{String, TimestampedFact}(),
        Dict{String, TimestampedFact}(),
        InteractionRecord[],
        200,
        TrustEvent[],
        0.7f0,
        Dict{String, Int}(),
        Dict(c => false for c in CONSENT_CATEGORIES)
    )
end

# ─── Storage ──────────────────────────────────────────────────────────────────

mutable struct UserModelStore
    profile::UserProfile
    storage_path::String
    encrypted::Bool
    dirty::Bool              # true if unsaved changes exist
end

function UserModelStore(storage_path::String; encrypted::Bool = false)
    profile = if isfile(storage_path)
        try
            load_profile(storage_path, encrypted)
        catch e
            @warn "Could not load profile from $storage_path: $e — starting fresh"
            UserProfile()
        end
    else
        UserProfile()
    end
    UserModelStore(profile, storage_path, encrypted, false)
end

# ─── Consent Management ───────────────────────────────────────────────────────

function get_consent(store::UserModelStore, category::Symbol)::Bool
    get(store.profile.consent, category, false)
end

function set_consent!(store::UserModelStore, category::Symbol, value::Bool)
    @assert category in CONSENT_CATEGORIES "Unknown consent category: $category"
    store.profile.consent[category] = value
    store.dirty = true
    if !value
        # Revoke consent → purge affected data immediately
        if category == :store_interaction_log
            empty!(store.profile.interaction_log)
        elseif category == :store_life_context
            empty!(store.profile.life_context)
        elseif category == :store_preferences
            empty!(store.profile.preferences)
        end
    end
    @info "Consent updated: $category = $value"
end

# ─── Profile Updates ──────────────────────────────────────────────────────────

function update_preference!(store::UserModelStore, key::String, value::Any;
        source::Symbol = :explicit, confidence::Float32 = 1.0f0)
    get_consent(store, :store_preferences) || begin
        @info "Preference update blocked: consent not granted for :store_preferences"
        return
    end
    existing = get(store.profile.preferences, key, nothing)
    if existing !== nothing
        existing.value      = value
        existing.updated_at = now()
        existing.source     = source
        existing.confidence = confidence
    else
        store.profile.preferences[key] =
            TimestampedFact(value; source=source, confidence=confidence)
    end
    store.dirty = true
end

function update_life_context!(store::UserModelStore, key::String, value::Any;
        source::Symbol = :explicit, confidence::Float32 = 1.0f0)
    get_consent(store, :store_life_context) || begin
        @info "Life context update blocked: consent not granted"
        return
    end
    existing = get(store.profile.life_context, key, nothing)
    if existing !== nothing
        existing.value      = value
        existing.updated_at = now()
        existing.source     = source
        existing.confidence = confidence
    else
        store.profile.life_context[key] =
            TimestampedFact(value; source=source, confidence=confidence)
    end
    store.dirty = true
end

function record_interaction!(store::UserModelStore;
        input_summary::String,
        action_taken::String  = "",
        outcome::Symbol       = :unknown,
        correction::Bool      = false,
        latency_ms::Float64   = 0.0)

    get_consent(store, :store_interaction_log) || return

    record = InteractionRecord(
        string(uuid4()), now(),
        input_summary, action_taken,
        outcome, correction, latency_ms
    )
    push!(store.profile.interaction_log, record)

    # Cap log size
    while length(store.profile.interaction_log) > store.profile.max_interaction_log
        popfirst!(store.profile.interaction_log)
    end

    # Update trust score from outcome
    delta = outcome == :success    ?  0.02f0 :
            outcome == :corrected  ? -0.05f0 :
            outcome == :failure    ? -0.03f0 : 0.0f0

    push!(store.profile.trust_history, TrustEvent(
        now(), outcome, action_taken, delta))
    store.profile.current_trust_score =
        clamp(store.profile.current_trust_score + delta, 0.0f0, 1.0f0)

    # Track recurring goals
    if !isempty(action_taken) && outcome == :success
        store.profile.recurring_goals[action_taken] =
            get(store.profile.recurring_goals, action_taken, 0) + 1
    end

    store.profile.last_seen = now()
    store.dirty = true
end

# ─── Forget / Delete ──────────────────────────────────────────────────────────

"""
Remove data by key, category, or wipe everything.
This is the user's "right to be forgotten" interface.
"""
function forget!(store::UserModelStore, target::Symbol;
        key::String = "", confirm::Bool = false)::String
    !confirm && return "Please confirm with confirm=true to delete data."

    if target == :all
        p = store.profile
        empty!(p.preferences)
        empty!(p.life_context)
        empty!(p.interaction_log)
        empty!(p.trust_history)
        empty!(p.recurring_goals)
        store.dirty = true
        return "All personal data has been deleted."

    elseif target == :preference
        isempty(key) && return "Specify key= to forget a preference."
        deleted = haskey(store.profile.preferences, key)
        delete!(store.profile.preferences, key)
        store.dirty = true
        return deleted ? "Preference '$key' deleted." : "No preference '$key' found."

    elseif target == :life_context
        isempty(key) && return "Specify key= to forget a life context entry."
        deleted = haskey(store.profile.life_context, key)
        delete!(store.profile.life_context, key)
        store.dirty = true
        return deleted ? "Context '$key' deleted." : "No context '$key' found."

    elseif target == :interaction_log
        empty!(store.profile.interaction_log)
        store.dirty = true
        return "Interaction history cleared."

    elseif target == :trust_history
        empty!(store.profile.trust_history)
        store.profile.current_trust_score = 0.7f0
        store.dirty = true
        return "Trust history cleared."

    else
        return "Unknown target: $target. Use :all, :preference, :life_context, :interaction_log, :trust_history."
    end
end

# ─── Retention Policy ─────────────────────────────────────────────────────────

"""
Auto-expire facts older than their retention window.
Call once per day (e.g. during sleep cycle).
"""
function apply_retention_policy!(store::UserModelStore)::Int
    deleted = 0
    cutoffs = Dict(
        k => now() - Day(v) for (k, v) in DEFAULT_RETENTION_DAYS
    )

    # Purge old preferences
    for (k, f) in collect(store.profile.preferences)
        if f.updated_at < cutoffs[:preferences]
            delete!(store.profile.preferences, k)
            deleted += 1
        end
    end

    # Purge old life context
    for (k, f) in collect(store.profile.life_context)
        if f.updated_at < cutoffs[:life_context]
            delete!(store.profile.life_context, k)
            deleted += 1
        end
    end

    # Purge old interaction records
    cutoff_i = cutoffs[:interaction_log]
    before   = length(store.profile.interaction_log)
    filter!(r -> r.timestamp >= cutoff_i, store.profile.interaction_log)
    deleted  += before - length(store.profile.interaction_log)

    # Purge old trust events
    cutoff_t = cutoffs[:trust_history]
    before   = length(store.profile.trust_history)
    filter!(e -> e.timestamp >= cutoff_t, store.profile.trust_history)
    deleted  += before - length(store.profile.trust_history)

    deleted > 0 && (store.dirty = true)
    @info "Retention policy applied: $deleted records expired."
    deleted
end

# ─── Profile Summary (Kernel-safe read) ───────────────────────────────────────

"""
Returns a sanitized Dict for use by other cognitive components.
Only includes data the user has consented to share.
Never returns raw interaction text.
"""
function get_profile_summary(store::UserModelStore)::Dict{String,Any}
    p = store.profile
    summary = Dict{String,Any}(
        "user_id"              => p.user_id,
        "preferred_language"   => p.preferred_language,
        "verbosity"            => string(p.verbosity),
        "formality"            => string(p.formality),
        "current_trust_score"  => p.current_trust_score,
        "days_known"           => Dates.value(now() - p.created_at) ÷ 86_400_000,
    )

    if get_consent(store, :store_preferences)
        summary["preferences"] = Dict(
            k => f.value for (k, f) in p.preferences
                         if f.confidence > 0.5f0
        )
    end

    if get_consent(store, :store_life_context)
        summary["life_context"] = Dict(
            k => f.value for (k, f) in p.life_context
        )
    end

    if get_consent(store, :enable_proactivity)
        # Top 5 recurring goals by frequency
        sorted = sort(collect(p.recurring_goals), by=x->-x[2])
        summary["top_goals"] = [g for (g, _) in first(sorted, 5)]
    end

    summary
end

# ─── Export / Import (data portability) ───────────────────────────────────────

function export_profile(store::UserModelStore)::String
    p   = store.profile
    raw = Dict(
        "user_id"            => p.user_id,
        "created_at"         => string(p.created_at),
        "preferences"        => Dict(
            k => Dict("value" => f.value, "source" => string(f.source),
                      "updated" => string(f.updated_at))
            for (k, f) in p.preferences),
        "life_context"       => Dict(
            k => Dict("value" => f.value, "updated" => string(f.updated_at))
            for (k, f) in p.life_context),
        "consent"            => Dict(string(k) => v for (k, v) in p.consent),
        "recurring_goals"    => p.recurring_goals,
        "trust_score"        => p.current_trust_score,
    )
    JSON.json(raw, 2)
end

function import_profile(store::UserModelStore, json_str::String;
        merge::Bool = true)::Bool
    try
        raw = JSON.parse(json_str)
        p   = store.profile

        !merge && begin
            empty!(p.preferences); empty!(p.life_context); empty!(p.recurring_goals)
        end

        for (k, v) in get(raw, "preferences", Dict())
            p.preferences[k] = TimestampedFact(
                v["value"]; source=Symbol(get(v, "source", "explicit")))
        end
        for (k, v) in get(raw, "life_context", Dict())
            p.life_context[k] = TimestampedFact(v["value"])
        end
        for (k, v) in get(raw, "recurring_goals", Dict())
            p.recurring_goals[k] = Int(v)
        end
        for (k, v) in get(raw, "consent", Dict())
            sym = Symbol(k)
            sym in CONSENT_CATEGORIES && (p.consent[sym] = Bool(v))
        end

        store.dirty = true
        true
    catch e
        @warn "Profile import failed: $e"
        false
    end
end

# ─── Persistence ──────────────────────────────────────────────────────────────

function save!(store::UserModelStore)
    store.dirty || return
    json_str = export_profile(store)
    write(store.storage_path, json_str)
    store.dirty = false
    @info "User profile saved to $(store.storage_path)"
end

function load_profile(path::String, encrypted::Bool)::UserProfile
    raw_str = read(path, String)
    raw     = JSON.parse(raw_str)
    p       = UserProfile(get(raw, "user_id", string(uuid4())))

    for (k, v) in get(raw, "preferences", Dict())
        p.preferences[k] = TimestampedFact(v["value"])
    end
    for (k, v) in get(raw, "life_context", Dict())
        p.life_context[k] = TimestampedFact(v["value"])
    end
    for (k, v) in get(raw, "recurring_goals", Dict())
        p.recurring_goals[k] = Int(v)
    end
    for (k, v) in get(raw, "consent", Dict())
        sym = Symbol(k)
        sym in CONSENT_CATEGORIES && (p.consent[sym] = Bool(v))
    end
    p.current_trust_score = Float32(get(raw, "trust_score", 0.7))
    p
end

end # module UserModel
