#!/usr/bin/env julia
# migrate_knowledge_base.jl - Migrate JSONL knowledge base to SQLite
#
# This script migrates existing knowledge_base.jsonl data to the SQLite database.
# Run this once after updating to the SQLite-based KnowledgeBase module.
#
# Usage:
#   julia scripts/migrate_knowledge_base.jl
#   julia scripts/migrate_knowledge_base.jl --dry-run  # Preview without migrating

using Pkg
Pkg.activate(joinpath(@__DIR__, "..", "adaptive-kernel"))

using Dates
using JSON3

# Include required modules
include(joinpath(@__DIR__, "..", "adaptive-kernel", "persistence", "SQLiteMemory.jl"))
using .SQLiteMemory

const OLD_KB_PATH = joinpath(@__DIR__, "..", "persistence", "knowledge_base.jsonl")

total_migrated = 0
restricted_zones_migrated = 0
devices_migrated = 0
entries_migrated = 0
errors = 0

function migrate_entry(entry::Dict)
    global total_migrated, restricted_zones_migrated, devices_migrated, entries_migrated, errors

    try
        event = get(entry, :event, get(entry, "event", "unknown"))

        if event == "restricted_zone_added" || haskey(entry, :restricted_zones) || haskey(entry, "restricted_zones")
            # Migrate restricted zone entry
            zones = get(entry, :restricted_zones, get(entry, "restricted_zones", []))
            reason = get(entry, :reason, get(entry, "reason", "Migrated from JSONL"))

            if isa(zones, Vector) && !isempty(zones)
                for target in zones
                    SQLiteMemory.addRestrictedZone(target, reason)
                    restricted_zones_migrated += 1
                end
            end
            total_migrated += 1

        elseif event == "device_discovered" || haskey(entry, :device_ip) || haskey(entry, "device_ip")
            # Migrate device entry
            ip = get(entry, :device_ip, get(entry, "device_ip", ""))
            vendor = get(entry, :mac_vendor, get(entry, "mac_vendor", "Unknown"))
            hostname = get(entry, :hostname, get(entry, "hostname", ""))

            if !isempty(ip)
                SQLiteMemory.addKnownDevice(ip, vendor; hostname=hostname)
                devices_migrated += 1
                total_migrated += 1
            end

        else
            # Migrate as generic knowledge entry
            category = get(entry, :category, get(entry, "category", "general"))
            SQLiteMemory.addKnowledgeEntry(event, entry; category=category)
            entries_migrated += 1
            total_migrated += 1
        end

        return true
    catch e
        global errors
        @warn "Failed to migrate entry" entry=entry error=e
        errors += 1
        return false
    end
end

function migrate_jsonl_to_sqlite(dry_run::Bool=false)
    println("="^70)
    println("KNOWLEDGE BASE MIGRATION: JSONL → SQLite")
    println("="^70)

    # Check if old knowledge base exists
    if !isfile(OLD_KB_PATH)
        println("⚠️  No old knowledge base found at: $OLD_KB_PATH")
        println("   Nothing to migrate.")
        return 0
    end

    # Count lines first
    println("\n📁 Source: $OLD_KB_PATH")
    total_lines = countlines(OLD_KB_PATH)
    println("   Found $total_lines entries to migrate")

    if dry_run
        println("\n🔍 DRY RUN MODE - No changes will be made")
        println("   Would migrate:")
    else
        println("\n🚀 Starting migration...")
    end

    # Initialize database
    if !dry_run
        SQLiteMemory.init_memory_db()
        println("   ✓ SQLite database initialized")
    end

    # Read and migrate each line
    processed = 0
    open(OLD_KB_PATH, "r") do io
        for line in eachline(io)
            isempty(strip(line)) && continue

            try
                entry = JSON3.read(line, Dict{Symbol, Any})

                if dry_run
                    # Just count and categorize
                    event = get(entry, :event, get(entry, "event", "unknown"))
                    global total_migrated
                    total_migrated += 1

                    if event == "restricted_zone_added" || haskey(entry, :restricted_zones)
                        global restricted_zones_migrated
                        zones = get(entry, :restricted_zones, get(entry, "restricted_zones", []))
                        restricted_zones_migrated += isa(zones, Vector) ? length(zones) : 1
                    elseif event == "device_discovered" || haskey(entry, :device_ip)
                        global devices_migrated
                        devices_migrated += 1
                    else
                        global entries_migrated
                        entries_migrated += 1
                    end
                else
                    # Actually migrate
                    migrate_entry(entry)
                end

                processed += 1
                if processed % 100 == 0
                    print("\r   Progress: $processed/$total_lines entries...")
                end

            catch e
                global errors
                @warn "Failed to parse line" line=line[1:min(50, length(line))] error=e
                errors += 1
            end
        end
    end

    println("\r   Progress: $processed/$total_lines entries... Done!")

    # Print summary
    println("\n" * "="^70)
    println("MIGRATION SUMMARY")
    println("="^70)
    println("Total entries processed: $processed")
    println("  - Restricted zones:    $restricted_zones_migrated")
    println("  - Known devices:       $devices_migrated")
    println("  - Knowledge entries:   $entries_migrated")
    if errors > 0
        println("  - Errors:              $errors")
    end

    if !dry_run && errors == 0
        println("\n✅ Migration completed successfully!")

        # Verify migration
        stats = SQLiteMemory.getKnowledgeBaseStats()
        println("\n📊 Database statistics:")
        println("   - Restricted zones: $(stats["restricted_zone_count"])")
        println("   - Total vetos: $(stats["total_vetos"])")

        # Backup old file
        backup_path = OLD_KB_PATH * ".backup." * Dates.format(now(), "yyyymmdd_HHMMSS")
        cp(OLD_KB_PATH, backup_path)
        println("\n💾 Old knowledge base backed up to:")
        println("   $backup_path")

        println("\n📝 Next steps:")
        println("   1. Test the new system: julia -e 'include(\"legos/KnowledgeBase.jl\"); using .KnowledgeBase; println(KnowledgeBase.get_performance_trend())'")
        println("   2. Remove old backup when satisfied: rm $backup_path")

    elseif dry_run
        println("\n🔍 Dry run complete. Run without --dry-run to perform actual migration.")
    else
        println("\n⚠️  Migration completed with $errors errors.")
    end

    return total_migrated
end

# Main
if abspath(PROGRAM_FILE) == @__FILE__
    dry_run = "--dry-run" in ARGS || "-n" in ARGS

    if "--help" in ARGS || "-h" in ARGS
        println("Usage: julia migrate_knowledge_base.jl [OPTIONS]")
        println()
        println("Options:")
        println("  --dry-run, -n    Preview migration without making changes")
        println("  --help, -h       Show this help message")
        exit(0)
    end

    migrate_jsonl_to_sqlite(dry_run)
end
