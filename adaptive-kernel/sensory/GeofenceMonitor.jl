module GeofenceMonitor

using JSON
using Logging

include(joinpath(@__DIR__, "..", "capabilities", "gps_location.jl"))
using .GPSLocation

include(joinpath(@__DIR__, "..", "kernel", "ipc", "WardenSocket.jl"))
using .WardenSocket

export Geofence, check_geofences, calculate_distance, create_default_geofences
export monitor_and_notify, get_current_location, is_within_geofence
export run_monitoring_cycle, default_notify

struct Geofence
    name::String
    latitude::Float64
    longitude::Float64
    radius_meters::Float64
    notify_on_enter::Bool
    notify_on_exit::Bool
    message_template::String
end

function Base.show(io::IO, fence::Geofence)
    print(io, "Geofence($(fence.name): $(fence.latitude), $(fence.longitude), $(fence.radius_meters)m)")
end

function calculate_distance(lat1::Float64, lon1::Float64, lat2::Float64, lon2::Float64)::Float64
    R = 6371000.0
    
    lat1_rad = deg2rad(lat1)
    lat2_rad = deg2rad(lat2)
    delta_lat = deg2rad(lat2 - lat1)
    delta_lon = deg2rad(lon2 - lon1)
    
    a = sin(delta_lat / 2)^2 + cos(lat1_rad) * cos(lat2_rad) * sin(delta_lon / 2)^2
    c = 2 * atan(sqrt(a), sqrt(1 - a))
    
    return R * c
end

function is_within_geofence(lat::Float64, lon::Float64, fence::Geofence)::Bool
    distance = calculate_distance(lat, lon, fence.latitude, fence.longitude)
    return distance <= fence.radius_meters
end

function check_geofences(current_lat::Float64, current_lon::Float64, fences::Vector{Geofence})::Vector{Tuple{Geofence, String}}
    triggered = Vector{Tuple{Geofence, String}}()
    
    for fence in fences
        inside = is_within_geofence(current_lat, current_lon, fence)
        
        if inside && fence.notify_on_enter
            message = replace(fence.message_template, "{action}" => "entered")
            push!(triggered, (fence, message))
        elseif !inside && fence.notify_on_exit
            message = replace(fence.message_template, "{action}" => "exited")
            push!(triggered, (fence, message))
        end
    end
    
    return triggered
end

function check_geofences(current_lat::Float64, current_lon::Float64, fences::Vector{Geofence}, previous_state::Dict{String, Bool})::Tuple{Vector{Tuple{Geofence, String}}, Dict{String, Bool}}
    triggered = Vector{Tuple{Geofence, String}}()
    current_state = Dict{String, Bool}()
    
    for fence in fences
        inside = is_within_geofence(current_lat, current_lon, fence)
        current_state[fence.name] = inside
        
        was_inside = get(previous_state, fence.name, false)
        
        if inside && !was_inside && fence.notify_on_enter
            message = replace(fence.message_template, "{action}" => "entered")
            push!(triggered, (fence, message))
        elseif !inside && was_inside && fence.notify_on_exit
            message = replace(fence.message_template, "{action}" => "exited")
            push!(triggered, (fence, message))
        end
    end
    
    return triggered, current_state
end

function create_default_geofences()::Vector{Geofence}
    return Geofence[
        Geofence(
            "Zarzis Free Trade Zone",
            33.8065,
            10.1815,
            500.0,
            true,
            true,
            "You have {action} the Zarzis Free Trade Zone"
        ),
        Geofence(
            "Customs Office",
            33.8125,
            10.1950,
            100.0,
            true,
            true,
            "You have {action} the Customs Office area"
        ),
        Geofence(
            "Home",
            33.7850,
            10.1650,
            150.0,
            true,
            true,
            "You have {action} Home"
        )
    ]
end

function get_current_location()::Dict{String, Any}
    try
        result = GPSLocation.execute(Dict())
        if result["success"]
            return Dict(
                "success" => true,
                "latitude" => result["latitude"],
                "longitude" => result["longitude"],
                "altitude" => result["altitude"],
                "accuracy" => result["accuracy"],
                "timestamp" => result["timestamp"]
            )
        else
            return Dict("success" => false, "error" => "Failed to get location")
        end
    catch e
        return Dict("success" => false, "error" => string(e))
    end
end

function monitor_and_notify(
    location_result::Dict,
    fences::Vector{Geofence},
    notify_func::Function
)::Dict{String, Any}
    
    if !location_result["success"]
        return Dict("success" => false, "error" => location_result["error"])
    end
    
    current_lat = location_result["latitude"]
    current_lon = location_result["longitude"]
    
    triggered = check_geofences(current_lat, current_lon, fences)
    
    notifications_sent = 0
    for (fence, message) in triggered
        try
            notify_func(message)
            notifications_sent += 1
        catch e
            @warn "Failed to send notification for $(fence.name): $e"
        end
    end
    
    return Dict(
        "success" => true,
        "location" => Dict("lat" => current_lat, "lon" => current_lon),
        "triggered_count" => length(triggered),
        "notifications_sent" => notifications_sent,
        "triggered" => [(f.name, msg) for (f, msg) in triggered]
    )
end

function default_notify(message::String)
    if WardenSocket.is_warden_available()
        response = WardenSocket.notify(message)
        if !response.success
            @warn "Warden notification failed: $(response.error)"
        end
    else
        @warn "Warden not available for notification"
    end
end

function run_monitoring_cycle(fences::Vector{Geofence}=create_default_geofences(); notify_func::Function=default_notify)
    location_result = get_current_location()
    return monitor_and_notify(location_result, fences, notify_func)
end

end # module
