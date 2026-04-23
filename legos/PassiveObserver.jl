#!/usr/bin/env julia
# legos/PassiveObserver.jl - Passive Network Observer "Lego"
#
# This module implements the "PassiveObserver" - a low-impact network discovery
# mechanism that establishes "normalcy" by mapping the home network topology.
#
# Key Features:
#   - Uses nmap with -sn (No port scan) for passive ping sweep
#   - Compares discovered devices against KnowledgeBase "Normalcy Baseline"
#   - Triggers long-term memory entries for new devices
#   - Integrates with Chronos scheduler for 30-minute periodic sweeps
#
# SECURITY: All network actions are proposed to the Warden via SocketClient
# for safety validation before execution.

module PassiveObserver

using JSON3
using Dates

# Include dependencies
include("KnowledgeBase.jl")
include("SocketClient.jl")

# ============================================================================
# Configuration
# ============================================================================

"""
Home subnet for passive observation
Adjust to your local network (Tunis network: 192.168.1.0/24)
"""
const HOME_SUBNET = "192.168.1.0/24"

"""
Interval for passive sweeps (in minutes)
"""
const SWEEP_INTERVAL_MINUTES = 30

"""
Path to store discovered device history
"""
const DEVICE_HISTORY_PATH = joinpath(dirname(@__FILE__), "..", "persistence", "device_history.jsonl")

# ============================================================================
# Types
# ============================================================================

"""
Represents a discovered network device
"""
struct NetworkDevice
    ip::String
    mac::String
    mac_vendor::String
    hostname::String
    status::Symbol  # :online, :offline, :unknown
    last_seen::DateTime
end

"""
Passive observation result
"""
struct ObservationResult
    timestamp::DateTime
    subnet::String
    devices::Vector{NetworkDevice}
    new_devices::Vector{NetworkDevice}
    known_devices::Vector{NetworkDevice}
end

# ============================================================================
# Core Functions
# ============================================================================

"""
    pulse_check()

Perform a background normalcy sweep by proposing an nmap ping sweep to the Warden.

This is the main entry point for passive observation. It proposes a low-impact
ping sweep using nmap -sn (no port scan) to stay below the risk threshold.

# Example
```julia
PassiveObserver.pulse_check()
```
"""
function pulse_check()
    println("📡 OBSERVER: Performing background normalcy sweep...")
    println("   Subnet: $HOME_SUBNET")
    println("   Mode: passive_observation (nmap -sn)")
    
    # Propose a low-impact ping sweep to the Warden
    # We use -sn (No port scan) to stay below the risk threshold
    success = SocketClient.propose_action(
        "nmap_ping_sweep", 
        HOME_SUBNET, 
        priority=1, 
        metadata=Dict(
            "mode" => "passive_observation",
            "description" => "Network topology discovery for normalcy baseline",
            "nmap_flags" => "-sn -T4"
        )
    )
    
    if success
        println("   ✓ Ping sweep proposal sent to Warden")
    else
        println("   ✗ Failed to send proposal to Warden")
    end
    
    return success
end

"""
    analyze_sweep(results::Vector{Dict}) -> ObservationResult

Analyze the results of a network sweep and compare against the normalcy baseline.

# Arguments
- `results::Vector{Dict}`: Array of device dictionaries from nmap output

# Returns
- `ObservationResult`: Structured observation result with new/known devices
"""
function analyze_sweep(results::Vector{Dict})::ObservationResult
    println("📊 OBSERVER: Analyzing sweep results...")
    
    devices = NetworkDevice[]
    new_devices = NetworkDevice[]
    known_devices = NetworkDevice[]
    
    for device_dict in results
        # Parse device information
        ip = get(device_dict, "ip", get(device_dict, "addr", "unknown"))
        mac = get(device_dict, "mac", get(device_dict, "addr", "unknown"))
        mac_vendor = get(device_dict, "mac_vendor", get(device_dict, "vendor", "Unknown"))
        hostname = get(device_dict, "hostname", get(device_dict, "name", "unknown"))
        status_str = get(device_dict, "state", "unknown")
        
        status = status_str == "up" ? :online : :offline
        
        device = NetworkDevice(
            ip,
            mac,
            mac_vendor,
            hostname,
            status,
            now()
        )
        
        push!(devices, device)
        
        # Check against KnowledgeBase normalcy baseline
        is_known, reason = KnowledgeBase.check_target_history(ip)
        
        if !is_known
            # NEW DEVICE DETECTED
            println("   ✨ NEW DEVICE DETECTED: $ip ($mac_vendor)")
            push!(new_devices, device)
            
            # Trigger an 'Entry' in long-term memory to label this as 'Known'
            KnowledgeBase.add_known_device(ip, mac_vendor)
        else
            # Known device
            println("   ✓ Known device: $ip ($mac_vendor)")
            push!(known_devices, device)
        end
    end
    
    result = ObservationResult(
        now(),
        HOME_SUBNET,
        devices,
        new_devices,
        known_devices
    )
    
    # Save observation to history
    _save_observation(result)
    
    return result
end

"""
    add_known_device(ip::String, mac_vendor::String)

Add a device to the known devices list in the KnowledgeBase.

This is called when a new device is discovered during passive observation.
The device is recorded in the knowledge base for future reference.

# Arguments
- `ip::String`: IP address of the device
- `mac_vendor::String`: MAC vendor/manufacturer string
"""
function add_known_device(ip::String, mac_vendor::String)
    try
        # Create knowledge base entry
        entry = Dict{Symbol, Any}(
            :timestamp => Dates.format(now(), "yyyy-mm-dd HH:MM:SS"),
            :event => "device_discovered",
            :device_ip => ip,
            :mac_vendor => mac_vendor,
            :source => "passive_observer"
        )
        
        # Append to knowledge base
        KnowledgeBase.add_restricted_zone(ip; reason="Known device: $mac_vendor")
        
        println("   📚 Device $ip added to normalcy baseline")
    catch e
        @warn "Failed to add known device: $e"
    end
end

"""
    _save_observation(result::ObservationResult)

Save observation result to device history file.
"""
function _save_observation(result::ObservationResult)
    try
        # Ensure directory exists
        mkpath(dirname(DEVICE_HISTORY_PATH))
        
        # Create entry
        entry = Dict(
            "timestamp" => string(result.timestamp),
            "subnet" => result.subnet,
            "total_devices" => length(result.devices),
            "new_devices" => [d.ip for d in result.new_devices],
            "known_devices" => [d.ip for d in result.known_devices]
        )
        
        # Append to file (JSON Lines format)
        open(DEVICE_HISTORY_PATH, "a") do io
            JSON3.write(io, entry)
            println(io, "")
        end
        
        println("   💾 Observation saved to device history")
    catch e
        @warn "Failed to save observation: $e"
    end
end

"""
    get_observed_devices() -> Vector{NetworkDevice}

Get all devices observed in the most recent sweep.
"""
function get_observed_devices()::Vector{NetworkDevice}
    devices = NetworkDevice[]
    
    if !isfile(DEVICE_HISTORY_PATH)
        return devices
    end
    
    try
        lines = readlines(DEVICE_HISTORY_PATH)
        isempty(lines) && return devices
        
        # Get most recent entry
        last_line = lines[end]
        isempty(strip(last_line)) && return devices
        
        entry = JSON3.read(last_line, Dict{String, Any})
        
        # This would need to parse the full device info
        # For now, return empty as we store minimal info
    catch e
        @warn "Failed to read device history: $e"
    end
    
    return devices
end

"""
    on_chronos_tick()

Hook into the Chronos scheduler for 30-minute periodic sweeps.

This function should be called by the cognitive loop every tick.
It checks if it's time for a passive observation sweep (every 30 minutes).

# Example
```julia
function on_chronos_tick()
    # Every 30 minutes, map the environment
    if minute(now()) % 30 == 0
        PassiveObserver.pulse_check()
    end
end
```
"""
function on_chronos_tick()
    current_minute = Dates.minute(now())
    
    # Every 30 minutes (at minute 0 and 30)
    if current_minute % 30 == 0
        println("⏰ CHRONOS: Triggering passive network observation")
        pulse_check()
    end
end

"""
    get_observer_status() -> Dict{String, Any}

Get current status of the passive observer.
"""
function get_observer_status()::Dict{String, Any}
    return Dict(
        "module" => "PassiveObserver",
        "subnet" => HOME_SUBNET,
        "sweep_interval_minutes" => SWEEP_INTERVAL_MINUTES,
        "device_history_path" => DEVICE_HISTORY_PATH,
        "history_exists" => isfile(DEVICE_HISTORY_PATH)
    )
end

# ============================================================================
# Exports
# ============================================================================

export
    NetworkDevice,
    ObservationResult,
    pulse_check,
    analyze_sweep,
    add_known_device,
    on_chronos_tick,
    get_observer_status,
    get_observed_devices,
    HOME_SUBNET,
    SWEEP_INTERVAL_MINUTES

end # module PassiveObserver
