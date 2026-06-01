#!/usr/bin/env julia
# Logging.jl - Centralized logging for ITHERIS modules
# Writes timestamped logs to joinpath(homedir(), ".itheris/logs/

module ItherisLogging

using Dates

const LOG_DIR = joinpath(homedir(), ".itheris", "logs")

"""
    log_event(event_type::String, message::String, metadata::Dict=Dict())

Log an event with timestamp to the appropriate log file.
Creates log directory if it doesn't exist.

# Arguments
- `event_type::String`: Type of event (e.g., "autonomy", "recon", "memory", "policy")
- `message::String`: Log message
- `metadata::Dict`: Optional additional data to include
"""
function log_event(event_type::String, message::String, metadata::Dict=Dict())
    try
        # Ensure log directory exists
        mkpath(LOG_DIR)

        # Generate timestamp
        timestamp = now()
        timestamp_str = Dates.format(timestamp, "yyyy-mm-dd HH:MM:SS")

        # Create log filename
        date_str = Dates.format(timestamp, "yyyy-mm-dd")
        log_file = joinpath(LOG_DIR, "$(event_type)_$(date_str).log")

        # Format log entry
        log_entry = "[$timestamp_str] $event_type: $message"

        # Add metadata if provided
        if !isempty(metadata)
            metadata_str = join(["$k=$v" for (k,v) in metadata], ", ")
            log_entry *= " | $metadata_str"
        end

        log_entry *= "\n"

        # Write to file (append mode)
        open(log_file, "a") do f
            write(f, log_entry)
        end

        # Also print to console for debugging
        println("[$event_type] $message")

    catch e
        # Fallback to stderr if logging fails
        @error "Failed to write to log: $e"
        println(stderr, "LOG_ERROR: $e")
    end
end

# Convenience functions for each module
autonomy_log(message::String, metadata::Dict=Dict()) = log_event("autonomy", message, metadata)
recon_log(message::String, metadata::Dict=Dict()) = log_event("recon", message, metadata)
memory_log(message::String, metadata::Dict=Dict()) = log_event("memory", message, metadata)
policy_log(message::String, metadata::Dict=Dict()) = log_event("policy", message, metadata)

export log_event, autonomy_log, recon_log, memory_log, policy_log

end  # module ItherisLogging