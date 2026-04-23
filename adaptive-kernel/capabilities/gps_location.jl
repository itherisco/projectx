# capabilities/gps_location.jl - GPS Location Capability
# Provides location data for geofencing and contextual awareness

module GPSLocation

using JSON
using Dates

export meta, execute

function meta()::Dict{String, Any}
    return Dict(
        "id" => "gps_location",
        "name" => "GPS Location",
        "description" => "Get current GPS coordinates (latitude, longitude, altitude)",
        "inputs" => Dict(),
        "outputs" => Dict(
            "latitude" => "float",
            "longitude" => "float",
            "altitude" => "float",
            "accuracy" => "float",
            "timestamp" => "string"
        ),
        "cost" => 0.02,
        "risk" => "low",
        "reversible" => true
    )
end

function execute(params::Dict)::Dict{String, Any}
    latitude = 0.0
    longitude = 0.0
    altitude = 0.0
    accuracy = 0.0
    source = "mock"
    
    # Try to get real GPS data from gpsd if available
    try
        # Method 1: Try gpsd client if available
        if haskey(params, "use_mock") && params["use_mock"] == false
            # Attempt to connect to gpsd daemon
            # This would require gpsd client library
            # For now, fall through to mock
        end
    catch e
        # Fall back to mock
    end
    
    # Method 2: Check for GPS device data
    gps_devices = ["/dev/ttyUSB0", "/dev/ttyACM0", "/dev/gps0"]
    for device in gps_devices
        if isfile(device)
            source = "device:$device"
            break
        end
    end
    
    # Method 3: Mock location (Tunisia - user's location based on plans)
    # User is near Zarzis, Tunisia
    # In production, this would use real GPS or GPSD
    latitude = get(params, "latitude", 33.8065)
    longitude = get(params, "longitude", 10.1815)
    altitude = get(params, "altitude", 15.0)
    accuracy = get(params, "accuracy", 10.0)
    source = get(params, "source", "mock:tunisia_default")
    
    # Check for environment override (for testing)
    if haskey(ENV, "ITHERIS_GPS_LAT") && haskey(ENV, "ITHERIS_GPS_LON")
        latitude = parse(Float64, ENV["ITHERIS_GPS_LAT"])
        longitude = parse(Float64, ENV["ITHERIS_GPS_LON"])
        source = "env_override"
    end
    
    return Dict(
        "success" => true,
        "latitude" => latitude,
        "longitude" => longitude,
        "altitude" => altitude,
        "accuracy" => accuracy,
        "source" => source,
        "timestamp" =>Dates.now()
    )
end

end # module