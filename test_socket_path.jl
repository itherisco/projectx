#!/usr/bin/env julia

# Test script to verify SOCKET_BASE_DIR calculation
using Base: homedir

# Replicate the logic from SocketConnector.jl
function get_socket_base_dir()
    # 1. Try ITHERIS_SOCKET_PATH environment variable first
    path = get(ENV, "ITHERIS_SOCKET_PATH", "")
    if !isempty(path) && !isempty(strip(path))
        extracted_dir = splitdir(path)[1]
        if !isempty(extracted_dir) && extracted_dir != path
            @debug "Using ITHERIS_SOCKET_PATH directory: $extracted_dir"
            return extracted_dir
        else
            @debug "Invalid ITHERIS_SOCKET_PATH format, trying system path fallback"
        end
    else
        @debug "ITHERIS_SOCKET_PATH not set or empty, trying system path fallback"
    end

    # 2. Try system path /run/itheris if env var not available
    sys_dir = "/run/itheris"
    if isdir(sys_dir)
        @debug "Using system path: $sys_dir"
        return sys_dir
    else
        # 3. Try user-writable path ~/.itheris/run if system path not available
        user_dir = joinpath(homedir(), ".itheris", "run")
        try
            # Attempt to create if doesn't exist
            if !isdir(user_dir)
                mkpath(user_dir)
            end
            # Verify we can write to it
            if isdir(user_dir)
                @debug "Using user-writable path: $user_dir"
                return user_dir
            else
                @debug "User-writable path unavailable, falling back to temp path"
                return "/tmp/itheris"
            end
        catch e
            @debug "Could not create user-writable path: $e, falling back to temp path"
            return "/tmp/itheris"
        end
    end
end

socket_base_dir = get_socket_base_dir()
println("SOCKET_BASE_DIR: $socket_base_dir")

sensor_socket_path = joinpath(socket_base_dir, "itheris_sensor.sock")
println("SOCKET_PATH_SENSOR: $sensor_socket_path")
println("Sensor socket exists: ", ispath(sensor_socket_path))

actions_socket_path = joinpath(socket_base_dir, "itheris_actions.sock")
println("SOCKET_PATH_ACTIONS: $actions_socket_path")
println("Actions socket exists: ", ispath(actions_socket_path))

bridge_socket_path = joinpath(socket_base_dir, "itheris_bridge.sock")
println("SOCKET_PATH_BRIDGE: $bridge_socket_path")
println("Bridge socket exists: ", ispath(bridge_socket_path))

legacy_socket_path = joinpath(socket_base_dir, "itheris.sock")
println("SOCKET_PATH: $legacy_socket_path")
println("Legacy socket exists: ", ispath(legacy_socket_path))