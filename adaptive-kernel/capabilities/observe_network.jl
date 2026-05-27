module ObserveNetwork
export meta, execute

function meta()::Dict{String,Any}
    return Dict(
        "id"=>"observe_network",
        "name"=>"Observe Network",
        "description"=>"Collect simple network stats (connectivity, latency)",
        "inputs"=>Dict("host"=>"string"),
        "outputs"=>Dict("rtt_ms"=>"float","reachable"=>"bool"),
        "cost"=>0.02,
        "risk"=>"low",
        "reversible"=>true,
        "confidence_model"=>"empirical"
    )
end

# Helper: Check if IP is localhost (127.0.0.1, ::1) or RFC1918 private range
# RFC1918 ranges: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
function is_local_host(host::String)::Bool
    host == "127.0.0.1" && return true
    host == "localhost" && return true
    host == "::1" && return true
    
    # Check RFC1918 private ranges (allowed for local network communications)
    if startswith(host, "10.")
        return true
    end
    if startswith(host, "192.168.")
        return true
    end
    # 172.16.0.0/12 range (172.16.x.x - 172.31.x.x)
    m = match(r"^172\.(1[6-9]|2[0-9]|3[01])\.", host)
    if m !== nothing
        return true
    end
    
    return false
end

function execute(params::Dict{String,Any})::Dict{String,Any}
    # Security: Default to localhost only; use ENV for test host configuration
    test_host = get(ENV, "ITHERIS_NETWORK_TEST_HOST", "127.0.0.1")
    host = get(params, "host", test_host)
    
    # Security: Block external hosts to maintain local-only policy
    # RFC1918 addresses (10.x, 172.16-31.x, 192.168.x) are allowed for private network
    if !is_local_host(host)
        @warn "External network test host blocked by security policy: $host"
        return Dict("success"=>false, "error"=>"External hosts blocked by security policy", "data"=>Dict("reachable"=>false))
    end
    
    rtt = 0.0
    reachable = false
    try
        # perform a single ICMP ping via system ping if available
        cmd = `ping -c 1 -W 1 $host`
        out = read(cmd, String)
        m = match(r"time=(\d+\.\d+) ms", out)
        if m !== nothing
            rtt = parse(Float32, m.captures[1])
            reachable = true
        end
    catch
        reachable = false
        rtt = 0.0
    end
    return Dict("success"=>true, "effect"=>"net observed", "actual_confidence"=>0.85, "energy_cost"=>0.02, "data"=>Dict("rtt_ms"=>rtt, "reachable"=>reachable))
end

end