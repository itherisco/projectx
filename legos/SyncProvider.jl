#!/usr/bin/env julia
# ============================================================================
# SyncProvider.jl - Self-Healing Vulnerability Database Sync Module
# ============================================================================
#
# This module provides autonomous vulnerability database updates for Itheris.
# It downloads the latest vulnerability database from the AppThreat repository
# and performs integrity checking to ensure the database isn't corrupted.
#
# STAGE 10: Self-Healing System - Autonomous Updates
#   - Trigger: Via Rust TUI command (press 'u') or autonomous schedule
#   - Download: Fetch latest vdb-app.db from GitHub releases
#   - Integrity: Verify file size to prevent truncated downloads
#   - Update: Atomic move to production location
#   - Pulse: Send status back to Warden
#
# Usage:
#   using .SyncProvider
#   SyncProvider.update_vdb()  # Returns true/false
#
# Integration:
#   - Rust TUI sends: "COMMAND:SYNC_VDB"
#   - Julia responds: "STATE:System:VDB Sync Complete" or "STATE:System:VDB Sync Failed"
#
# ============================================================================

module SyncProvider

using Downloads
using SHA
using JSON

# ============================================================================
# CONFIGURATION & CONSTANTS
# ============================================================================

# Vulnerability database URL (AppThreat repository)
const DB_URL = "https://github.com/AppThreat/vulnerability-db/releases/latest/download/vdb-app.db"

# Local database path
const DB_PATH = joinpath(homedir(), ".itheris", "db", "vdb.db")

# Minimum expected file size (~100MB) for integrity check
const MIN_DB_SIZE = 100_000_000

# Socket path for Warden communication
const WARDEN_SOCKET_PATH = get(ENV, "ITHERIS_SOCKET_PATH", joinpath(homedir(), ".itheris/run/itheris.sock"))

# Command socket path for receiving commands from Rust TUI
const COMMAND_SOCKET_PATH = joinpath(homedir(), ".itheris/run/itheris_actions.sock")

# ============================================================================
# UTILITY FUNCTIONS
# ============================================================================

"""
    ensure_db_directory()

Ensure the database directory exists before download.
"""
function ensure_db_directory()
    db_dir = dirname(DB_PATH)
    if !isdir(db_dir)
        mkpath(db_dir)
        println("Created database directory: ", db_dir)
    end
end

"""
    send_to_warden(message::String)

Send a message to the Rust Warden via Unix Domain Socket.
"""
function send_to_warden(message::String)
    try
        conn = connect(WARDEN_SOCKET_PATH)
        write(conn, message)
        close(conn)
    catch e
        println("Warning: Could not send to Warden: ", e)
    end
end

"""
    compute_sha256(file_path::String)

Compute SHA256 hash of a file for integrity verification.
"""
function compute_sha256(file_path::String)
    if !isfile(file_path)
        return ""
    end
    
    open(file_path, "r") do io
        sha = SHA.sha256(io)
        return bytes2hex(sha)
    end
end

# ============================================================================
# CORE SYNC FUNCTIONS
# ============================================================================

"""
    update_vdb()

Download and update the vulnerability database with integrity checking.

# Returns
- `true`: If update was successful
- `false`: If update failed (network error, corrupted file, etc.)

# Workflow
1. Download to temporary file
2. Verify file size (not truncated)
3. Optionally verify SHA256 if .sha256 file available
4. Atomic move to production location
5. Send status pulse to Warden
"""
function update_vdb()
    # SECURITY: Gate network sync behind ITHERIS_SYNC_ENABLED flag
    sync_enabled = lowercase(get(ENV, "ITHERIS_SYNC_ENABLED", "false")) in ["1", "true", "yes"]
    if !sync_enabled
        println("[SyncProvider] Sync disabled (ITHERIS_SYNC_ENABLED not set) - returning cached/empty status")
        return false
    end

    println("SYSTEM: Initiating Autonomous Vulnerability Sync...")
    send_to_warden("STATE:System:VDB Sync Initiated")
    
    # Ensure directory exists
    ensure_db_directory()
    
    # Create temporary file path
    tmp_path = DB_PATH * ".tmp"
    tmp_sha_path = DB_PATH * ".tmp.sha256"
    
    try
        # 1. Download the database to temporary file
        println("Downloading from: ", DB_URL)
        println("Target: ", tmp_path)
        
        # Download with timeout (30 minutes for large file)
        Downloads.download(DB_URL, tmp_path; timeout=1800)
        
        # 2. Basic Integrity Check - Ensure file isn't truncated
        file_size = filesize(tmp_path)
        println("Downloaded file size: ", file_size, " bytes")
        
        if file_size < MIN_DB_SIZE
            println("ERROR: Downloaded file seems truncated (", file_size, " < ", MIN_DB_SIZE, ")")
            rm(tmp_path, force=true)
            send_to_warden("STATE:System:VDB Sync Failed:File Too Small")
            return false
        end
        
        # 3. Try to download and verify SHA256 checksum if available
        sha_url = DB_URL * ".sha256"
        try
            Downloads.download(sha_url, tmp_sha_path)
            if isfile(tmp_sha_path)
                expected_hash = strip(read(tmp_sha_path, String))
                actual_hash = compute_sha256(tmp_path)
                if expected_hash != actual_hash
                    println("ERROR: SHA256 mismatch!")
                    println("  Expected: ", expected_hash)
                    println("  Actual:   ", actual_hash)
                    rm(tmp_path, force=true)
                    rm(tmp_sha_path, force=true)
                    send_to_warden("STATE:System:VDB Sync Failed:Hash Mismatch")
                    return false
                end
                println("SHA256 verification: PASSED")
            end
        catch
            # SHA256 verification is optional - continue if it fails
            println("Note: SHA256 verification skipped (file not available)")
        end
        
        # Clean up SHA file
        rm(tmp_sha_path, force=true)
        
        # 4. Atomic move to production location
        if isfile(DB_PATH)
            # Backup existing file
            backup_path = DB_PATH * ".bak"
            mv(DB_PATH, backup_path, force=true)
            println("Backed up existing database to: ", backup_path)
        end
        
        mv(tmp_path, DB_PATH, force=true)
        
        # 5. Verify the final file
        if isfile(DB_PATH) && filesize(DB_PATH) >= MIN_DB_SIZE
            println("SUCCESS: Vulnerability Database Updated.")
            println("  Path: ", DB_PATH)
            println("  Size: ", filesize(DB_PATH), " bytes")
            send_to_warden("STATE:System:VDB Sync Complete")
            return true
        else
            println("ERROR: Final verification failed")
            send_to_warden("STATE:System:VDB Sync Failed:Verification")
            return false
        end
        
    catch e
        println("SYNC FAILURE: Check network connectivity.")
        println("Details: ", e)
        
        # Clean up temporary file
        rm(tmp_path, force=true)
        rm(tmp_sha_path, force=true)
        
        send_to_warden("STATE:System:VDB Sync Failed:$(string(e))")
        return false
    end
end

"""
    get_vdb_status()

Get the current status of the vulnerability database.

# Returns
- `Dict` with keys: :exists, :size, :path, :age_days
"""
function get_vdb_status()
    status = Dict{Symbol, Any}(
        :exists => false,
        :size => 0,
        :path => DB_PATH,
        :age_days => -1
    )
    
    if isfile(DB_PATH)
        status[:exists] = true
        status[:size] = filesize(DB_PATH)
        
        # Get file modification time
        mtime = stat(DB_PATH).mtime
        now_time = time()
        status[:age_days] = (now_time - mtime) / (24 * 60 * 60)
    end
    
    return status
end

"""
    is_update_needed(days_threshold::Int=7)

Check if an update is needed based on database age.

# Arguments
- `days_threshold::Int`: Age threshold in days (default: 7)
"""
function is_update_needed(days_threshold::Int=7)
    status = get_vdb_status()
    
    if !status[:exists]
        return true  # No database = needs update
    end
    
    return status[:age_days] > days_threshold
end

# ============================================================================
# COMMAND HANDLER
# ============================================================================

"""
    handle_sync_command()

Handle the SYNC_VDB command from the Rust Warden.
This is called when the TUI sends "COMMAND:SYNC_VDB"
"""
function handle_sync_command()
    println("Received SYNC_VDB command from Warden")
    result = update_vdb()
    return result
end

"""
    start_command_listener()

Start a background task that listens for commands from the Rust TUI.
This allows the Julia Brain to receive commands like SYNC_VDB.
"""
function start_command_listener()
    @async begin
        # Ensure the command socket directory exists
        cmd_dir = dirname(COMMAND_SOCKET_PATH)
        if !isdir(cmd_dir)
            mkpath(cmd_dir)
        end
        
        # Remove existing socket if present
        if isfile(COMMAND_SOCKET_PATH)
            rm(COMMAND_SOCKET_PATH)
        end
        
        # Create the listening socket
        server = listen(COMMAND_SOCKET_PATH)
        println("[SyncProvider] Command listener started on ", COMMAND_SOCKET_PATH)
        
        # Set socket to non-blocking mode
        
        while true
            try
                # Accept incoming connections (with timeout)
                sock = accept(server)
                
                # Read the command
                command = read(sock, String)
                command = strip(command)
                
                println("[SyncProvider] Received command: ", command)
                
                # Handle commands
                if command == "COMMAND:SYNC_VDB"
                    handle_sync_command()
                else
                    println("[SyncProvider] Unknown command: ", command)
                end
                
                close(sock)
            catch e
                # Timeout or error - continue listening
                sleep(0.1)
            end
        end
    end
end

# Auto-run if executed directly
if abspath(PROGRAM_FILE) == @__FILE__()
    println("Running manual VDB sync...")
    update_vdb()
end

end # module SyncProvider
