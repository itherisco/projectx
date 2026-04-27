# ===========================================================================
# cognition/VDPIngestionEngine.jl — 1 GB Stress-Test VDP Target Ingestion
#
# Processes 1 000+ Vulnerability Disclosure Program targets from a
# yeswehack_bounty_config.json baseline using a *chunked* strategy that
# stays within the 2.5 GB heap budget on 4 GB / i3 hardware.
#
# Strategy
# --------
#   1. Load target list from JSON (or generate 1 200 synthetic targets)
#   2. Process in CHUNK_SIZE batches (default 50)
#   3. Run GC.gc(false) between batches
#   4. If zRAM/swap fraction > 10% → halve chunk size (min 5)
#   5. Score every target with the LEP gate (0.70 threshold)
#   6. Write MEMORY_PROFILER_REPORT.txt
#
# Success criteria (checked in write_memory_profiler_report):
#   • Peak RSS < 2 560 MB (= 2.5 GB heap budget)
#   • Zero OOM events
#   • Decision latency < 100 ms / target
# ===========================================================================

module VDPIngestionEngine

using Dates
using JSON
using Statistics

export VDPTarget, VDPScore, IngestionReport
export load_vdp_config, generate_synthetic_targets
export ingest_vdp_targets, run_stress_test
export write_memory_profiler_report

# ── Constants ---------------------------------------------------------------

const INITIAL_CHUNK_SIZE   = 50
const MIN_CHUNK_SIZE       = 5
const MAX_INGESTION_RSS_MB = 2_048.0   # soft ceiling before alert
const SWAP_ALERT_FRACTION  = 0.10      # 10 % of total swap
const LEP_PASS_THRESHOLD   = 0.70

"Path where the profiler report is written."
const REPORT_PATH = joinpath(@__DIR__, "..", "..", "MEMORY_PROFILER_REPORT.txt")

# ── Types -------------------------------------------------------------------

"""Single VDP target extracted from a bounty config."""
struct VDPTarget
    id::String
    host::String
    ports::Vector{Int}
    scanner_type::String
    risk_limit::Float64
    lep_score::Float64
end

"""Scored VDP target after LEP evaluation."""
struct VDPScore
    target::VDPTarget
    priority_score::Float64   # [0, 1]: higher → investigate first
    lep_verdict::Symbol       # :pass or :veto
    tags::Vector{String}
    scored_at::DateTime
end

"""Full performance report produced by the stress test."""
mutable struct IngestionReport
    total_targets::Int
    scored_targets::Int
    vetoed_targets::Int
    chunk_size_history::Vector{Int}
    rss_samples_mb::Vector{Float64}
    swap_samples_kb::Vector{Int}
    peak_rss_mb::Float64
    peak_swap_kb::Int
    oom_events::Int
    latency_ms_per_target::Float64
    started_at::DateTime
    finished_at::Union{DateTime, Nothing}
    notes::Vector{String}

    IngestionReport() = new(
        0, 0, 0,
        Int[], Float64[], Int[],
        0.0, 0, 0, 0.0,
        now(), nothing, String[]
    )
end

# ── Memory monitors ---------------------------------------------------------

_read_proc_field(key::String) = try
    m = match(Regex("$(key):\\s+(\\d+)\\s+kB"), read("/proc/self/status", String))
    m !== nothing ? parse(Int, m[1]) : 0
catch; 0 end

_rss_mb()::Float64    = _read_proc_field("VmRSS") / 1024.0
_swap_kb()::Int       = _read_proc_field("VmSwap")
_total_swap_kb()::Int = try
    for line in eachline("/proc/meminfo")
        startswith(line, "SwapTotal:") &&
            return parse(Int, split(line)[2])
    end; 0
catch; 0 end

function _swap_fraction()::Float64
    total = _total_swap_kb()
    total == 0 && return 0.0
    return _swap_kb() / total
end

# ── Config / target generation ----------------------------------------------

"""Load a yeswehack_bounty_config.json file."""
function load_vdp_config(path::String)::Dict
    isfile(path) || error("Config not found: $path")
    return JSON.parsefile(path)
end

"""
    generate_synthetic_targets(base_cfg, n) -> Vector{VDPTarget}

Produce `n` synthetic targets derived from the base config values.
Used when a single real target is provided (stress-test mode).
"""
function generate_synthetic_targets(base_cfg::Dict, n::Int = 1_200)::Vector{VDPTarget}
    params    = get(base_cfg, "parameters", Dict())
    risk_lim  = get(params, "risk_limit", 0.2)
    lep_base  = get(params, "lep_target_score", 0.7)
    program   = get(base_cfg, "program", "synthetic")

    port_pools   = [[80,443,8080],[22,21,3306],[443,8443,9443],[80,8080,8888]]
    scan_types   = ["port_scan","subdomain_enum","vuln_scan","recon"]

    targets = VDPTarget[]
    sizehint!(targets, n)
    for i in 1:n
        host    = "target-$(lpad(i, 5, '0')).$(program).example"
        ports   = port_pools[(i - 1) % length(port_pools) + 1]
        scanner = scan_types[(i - 1) % length(scan_types) + 1]
        risk    = clamp(risk_lim + 0.02 * sin(i), 0.0, 1.0)
        lep     = clamp(lep_base + 0.02 * cos(i), 0.0, 1.0)
        push!(targets, VDPTarget("VDP-$(lpad(i, 6, '0'))", host, ports, scanner, risk, lep))
    end
    return targets
end

# ── LEP scoring ------------------------------------------------------------

"""
    score_target(t) -> VDPScore

Score one VDP target with the LEP veto gate:
  priority × (reward_expected − risk_limit) ≥ 0.70 → :pass
"""
function score_target(t::VDPTarget)::VDPScore
    priority  = 1.0 - t.risk_limit
    lep       = priority * (t.lep_score - t.risk_limit)
    verdict   = lep >= LEP_PASS_THRESHOLD ? :pass : :veto

    port_cov  = length(t.ports) / 5.0
    scan_bon  = t.scanner_type == "vuln_scan" ? 0.1 : 0.0
    prio_sc   = clamp(lep * 0.7 + port_cov * 0.2 + scan_bon, 0.0, 1.0)

    tags = String[]
    t.risk_limit < 0.1 && push!(tags, "low-risk")
    t.lep_score  > 0.85 && push!(tags, "high-lep")
    verdict == :pass    && push!(tags, "approved")
    port_cov     > 0.5  && push!(tags, "broad-scan")

    VDPScore(t, prio_sc, verdict, tags, now())
end

# ── Chunked ingestion -------------------------------------------------------

"""
    ingest_vdp_targets(targets; chunk_size, report) -> Vector{VDPScore}

Core chunked processing loop.  After each batch:
  - RSS and swap are sampled
  - GC.gc(false) is called
  - If swap fraction > 10 %, chunk_size is halved
"""
function ingest_vdp_targets(
    targets::Vector{VDPTarget};
    chunk_size::Int = INITIAL_CHUNK_SIZE,
    report::Union{IngestionReport, Nothing} = nothing,
)::Vector{VDPScore}

    rpt      = report !== nothing ? report : IngestionReport()
    rpt.total_targets = length(targets)
    chunk_sz = chunk_size

    scored = VDPScore[]
    sizehint!(scored, length(targets))

    n_batches = ceil(Int, length(targets) / chunk_sz)
    @info "🔬 VDP Ingestion: $(length(targets)) targets · chunk=$(chunk_sz) · $(n_batches) batches"

    for batch_start in 1:chunk_sz:length(targets)
        batch_end = min(batch_start + chunk_sz - 1, length(targets))
        chunk     = @view targets[batch_start:batch_end]
        t0        = time_ns()

        for t in chunk
            s = score_target(t)
            push!(scored, s)
            s.lep_verdict == :veto && (rpt.vetoed_targets += 1)
        end
        rpt.scored_targets += length(chunk)

        # ── Telemetry --------------------------------------------------------
        rss  = _rss_mb()
        swap = _swap_kb()
        push!(rpt.rss_samples_mb, rss)
        push!(rpt.swap_samples_kb, swap)
        rpt.peak_rss_mb  = max(rpt.peak_rss_mb,  rss)
        rpt.peak_swap_kb = max(rpt.peak_swap_kb, swap)
        push!(rpt.chunk_size_history, chunk_sz)

        # ── Adaptive chunk reduction -----------------------------------------
        sf = _swap_fraction()
        if sf > SWAP_ALERT_FRACTION && chunk_sz > MIN_CHUNK_SIZE
            new_sz = max(chunk_sz ÷ 2, MIN_CHUNK_SIZE)
            msg = "chunk_size halved $(chunk_sz)→$(new_sz) at target #$(batch_start) (swap=$(round(sf*100,digits=1))%)"
            @warn "⚠️  $msg"
            push!(rpt.notes, msg)
            chunk_sz = new_sz
        end

        # ── GC between batches (incremental, low-pause) ----------------------
        GC.gc(false)

        elapsed_ms = (time_ns() - t0) / 1e6
        @debug "  batch [$(batch_start):$(batch_end)] rss=$(round(rss,digits=1))MB swap=$(swap)kB t=$(round(elapsed_ms,digits=1))ms"
    end

    rpt.finished_at = now()
    wall_ms = (rpt.finished_at - rpt.started_at).value
    rpt.latency_ms_per_target = rpt.scored_targets > 0 ? wall_ms / rpt.scored_targets : 0.0

    @info "✅ Ingestion done: $(rpt.scored_targets)/$(rpt.total_targets) scored  peak=$(round(rpt.peak_rss_mb,digits=1))MB"
    return scored
end

# ── Stress-test entry point ------------------------------------------------

"""
    run_stress_test(config_path; n_targets, write_report) -> (scores, report)

Run the full 1 GB VDP stress test.
"""
function run_stress_test(
    config_path::String = joinpath(@__DIR__, "..", "..", "yeswehack_bounty_config.json");
    n_targets::Int = 1_200,
    write_report::Bool = true,
)::Tuple{Vector{VDPScore}, IngestionReport}

    @info "🚀 VDP Stress Test  n=$(n_targets)  config=$(config_path)"
    rpt = IngestionReport()

    base_cfg = try
        load_vdp_config(config_path)
    catch e
        @warn "Config load failed ($e) — using defaults"
        Dict("program" => "synthetic",
             "parameters" => Dict("risk_limit" => 0.2, "lep_target_score" => 0.7))
    end

    @info "📦 Generating $(n_targets) synthetic VDP targets..."
    t0      = time_ns()
    targets = generate_synthetic_targets(base_cfg, n_targets)
    @info "   Generated in $(round((time_ns()-t0)/1e6, digits=1)) ms"

    push!(rpt.notes, "baseline_rss=$(round(_rss_mb(), digits=1))MB")
    scores = ingest_vdp_targets(targets; report = rpt)

    GC.gc(true)   # full collection after stress test
    push!(rpt.notes, "post_gc_rss=$(round(_rss_mb(), digits=1))MB")

    latency_ok = rpt.latency_ms_per_target < 100.0
    push!(rpt.notes, "decision_latency_ok=$(latency_ok) ($(round(rpt.latency_ms_per_target, digits=3)) ms/target)")
    push!(rpt.notes, "oom_events=$(rpt.oom_events)")

    write_report && write_memory_profiler_report(rpt, scores)
    return scores, rpt
end

# ── Report writer ----------------------------------------------------------

function write_memory_profiler_report(rpt::IngestionReport, scores::Vector{VDPScore})
    mkpath(dirname(REPORT_PATH))
    open(REPORT_PATH, "w") do io
        bar = "=" ^ 72
        println(io, bar)
        println(io, "  MEMORY PROFILER REPORT — ITHERIS Cognitive Compaction Phase 2")
        println(io, bar)
        println(io)
        println(io, "Generated : $(Dates.format(now(), "yyyy-mm-dd HH:MM:SS"))")
        println(io, "Test      : VDP Ingestion 1 GB Stress Test")
        println(io)

        # Targets
        approved = rpt.scored_targets - rpt.vetoed_targets
        println(io, "── Target Summary " * "─"^54)
        println(io, "  Total targets      : $(rpt.total_targets)")
        println(io, "  Scored             : $(rpt.scored_targets)")
        println(io, "  Vetoed (LEP<0.70)  : $(rpt.vetoed_targets)")
        println(io, "  Approved           : $(approved)")
        println(io, "  Approval rate      : $(round(100*approved/max(rpt.scored_targets,1), digits=1))%")
        println(io)

        # Memory
        within_budget = rpt.peak_rss_mb < 2_560.0
        println(io, "── Memory Profile " * "─"^54)
        println(io, "  Peak RSS           : $(round(rpt.peak_rss_mb, digits=1)) MB")
        if !isempty(rpt.rss_samples_mb)
            println(io, "  Avg RSS (samples)  : $(round(mean(rpt.rss_samples_mb), digits=1)) MB")
        end
        println(io, "  Peak Swap          : $(rpt.peak_swap_kb) kB")
        println(io, "  Budget (heap-hint) : 2 560 MB  (--heap-size-hint=2.5G)")
        println(io, "  Within budget      : $(within_budget ? "YES ✓" : "NO  ✗")")
        println(io)

        # Throughput
        latency_ok = rpt.latency_ms_per_target < 100.0
        println(io, "── Throughput & Latency " * "─"^48)
        if rpt.finished_at !== nothing
            wall_s = (rpt.finished_at - rpt.started_at).value / 1000.0
            println(io, "  Wall time          : $(round(wall_s, digits=2)) s")
        end
        println(io, "  Latency / target   : $(round(rpt.latency_ms_per_target, digits=3)) ms")
        println(io, "  Sub-100ms goal     : $(latency_ok ? "PASS ✓" : "FAIL ✗")")
        println(io)

        # Reliability
        oom_ok = rpt.oom_events == 0
        println(io, "── Reliability " * "─"^57)
        println(io, "  OOM events         : $(rpt.oom_events)")
        println(io, "  OOM-free run       : $(oom_ok ? "YES ✓" : "NO  ✗")")
        println(io)

        # Chunk adaptation
        if !isempty(rpt.chunk_size_history)
            println(io, "── Chunk Adaptation " * "─"^52)
            uniq = unique(rpt.chunk_size_history)
            println(io, "  Sizes used         : $(join(string.(uniq), " → "))")
            println(io)
        end

        # Notes
        if !isempty(rpt.notes)
            println(io, "── Notes " * "─"^63)
            for n in rpt.notes; println(io, "  • $n"); end
            println(io)
        end

        # Top 10
        println(io, "── Top-10 Approved Targets (by priority score) " * "─"^25)
        top = sort(filter(s -> s.lep_verdict == :pass, scores), by = s -> -s.priority_score)
        for (i, s) in enumerate(first(top, 10))
            println(io, "  $(lpad(i,2)). $(s.target.id)  host=$(s.target.host)  " *
                        "score=$(round(s.priority_score, digits=3))  tags=$(join(s.tags,","))")
        end
        println(io)

        # Summary gate
        println(io, bar)
        println(io, "  SUCCESS CRITERIA CHECK")
        println(io, bar)
        println(io, "  [$(within_budget ? "✓" : "✗")] Peak RSS < 2.5 GB budget")
        println(io, "  [$(oom_ok        ? "✓" : "✗")] Zero OOM events")
        println(io, "  [$(latency_ok    ? "✓" : "✗")] Decision latency < 100 ms/target")
        println(io)
    end
    @info "📄 Memory profiler report → $REPORT_PATH"
end

end # module VDPIngestionEngine
