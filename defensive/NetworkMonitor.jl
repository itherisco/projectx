module NetworkMonitor

using Sockets: IPAddr, IPv4, IPv6
using Dates

export Connection, TrafficStats, BandwidthCounter, NetworkSnapshot
export track_connection, untrack_connection, get_active_connections
export record_traffic, get_bandwidth_usage, reset_bandwidth
export scan_connections, get_listening_ports, monitor_interface
export analyze_traffic_patterns, detect_anomalies

mutable struct Connection
    local_addr::IPAddr
    local_port::Int
    remote_addr::IPAddr
    remote_port::Int
    protocol::String
    status::String
    bytes_sent::UInt64
    bytes_recv::UInt64
    created_at::DateTime
    last_seen::DateTime
end

mutable struct TrafficStats
    packets_in::UInt64
    packets_out::UInt64
    bytes_in::UInt64
    bytes_out::UInt64
    connections_current::Int
    connections_total::UInt64
end

mutable struct BandwidthCounter
    bytes_sec::Float64
    last_bytes::UInt64
    last_time::DateTime
end

BandwidthCounter() = BandwidthCounter(0.0, 0, now())

mutable struct ConnectionTracker
    connections::Dict{Tuple{IPAddr,Int},Connection}
    stats::TrafficStats
    bandwidth::Dict{Symbol,BandwidthCounter}
end

function ConnectionTracker()
    return ConnectionTracker(
        Dict{Tuple{IPAddr,Int},Connection}(),
        TrafficStats(0, 0, 0, 0, 0, 0),
        Dict{Symbol,BandwidthCounter}()
    )
end

const GLOBAL_TRACKER = ConnectionTracker()

function track_connection(tracker::ConnectionTracker, local_addr::IPAddr, local_port::Int,
                        remote_addr::IPAddr, remote_port::Int, protocol::String="TCP")
    key = (remote_addr, remote_port)
    conn = Connection(local_addr, local_port, remote_addr, remote_port, protocol,
                    "ESTABLISHED", 0, 0, now(), now())
    tracker.connections[key] = conn
    tracker.stats.connections_current = length(tracker.connections)
    tracker.stats.connections_total += 1
    return conn
end

function track_connection(local_addr::IPAddr, local_port::Int,
                        remote_addr::IPAddr, remote_port::Int, protocol::String="TCP")
    return track_connection(GLOBAL_TRACKER, local_addr, local_port, remote_addr, 
                           remote_port, protocol)
end

function untrack_connection(tracker::ConnectionTracker, remote_addr::IPAddr, remote_port::Int)
    key = (remote_addr, remote_port)
    if haskey(tracker.connections, key)
        delete!(tracker.connections, key)
        tracker.stats.connections_current = length(tracker.connections)
        return true
    end
    return false
end

function untrack_connection(remote_addr::IPAddr, remote_port::Int)
    return untrack_connection(GLOBAL_TRACKER, remote_addr, remote_port)
end

function get_active_connections(tracker::ConnectionTracker)
    return collect(values(tracker.connections))
end

function get_active_connections()
    return get_active_connections(GLOBAL_TRACKER)
end

function update_connection_stats(tracker::ConnectionTracker, conn_key::Tuple{IPAddr,Int}, 
                                bytes_sent::UInt64, bytes_recv::UInt64)
    if haskey(tracker.connections, conn_key)
        conn = tracker.connections[conn_key]
        conn.bytes_sent += bytes_sent
        conn.bytes_recv += bytes_recv
        conn.last_seen = now()
        tracker.stats.bytes_in += bytes_recv
        tracker.stats.bytes_out += bytes_sent
        tracker.stats.packets_in += 1
        tracker.stats.packets_out += 1
    end
end

function record_traffic(tracker::ConnectionTracker, bytes_in::UInt64, bytes_out::UInt64)
    tracker.stats.bytes_in += bytes_in
    tracker.stats.bytes_out += bytes_out
    tracker.stats.packets_in += 1
    tracker.stats.packets_out += 1
end

function record_traffic(bytes_in::UInt64, bytes_out::UInt64)
    return record_traffic(GLOBAL_TRACKER, bytes_in, bytes_out)
end

function get_bandwidth_usage(tracker::ConnectionTracker, interface::Symbol=:default)
    if !haskey(tracker.bandwidth, interface)
        tracker.bandwidth[interface] = BandwidthCounter()
    end
    bw = tracker.bandwidth[interface]
    current_time = now()
    elapsed = (current_time - bw.last_time).value / 1000.0
    if elapsed > 0
        current_bytes = tracker.stats.bytes_in + tracker.stats.bytes_out
        bw.bytes_sec = (current_bytes - bw.last_bytes) / elapsed
        bw.last_bytes = current_bytes
        bw.last_time = current_time
    end
    return bw.bytes_sec
end

function get_bandwidth_usage(interface::Symbol=:default)
    return get_bandwidth_usage(GLOBAL_TRACKER, interface)
end

function reset_bandwidth(tracker::ConnectionTracker, interface::Symbol=:default)
    if haskey(tracker.bandwidth, interface)
        tracker.bandwidth[interface] = BandwidthCounter()
    end
    tracker.stats = TrafficStats(0, 0, 0, 0, tracker.stats.connections_current, 
                                 tracker.stats.connections_total)
end

function reset_bandwidth()
    return reset_bandwidth(GLOBAL_TRACKER)
end

function scan_connections(tracker::ConnectionTracker)
    return get_active_connections(tracker)
end

function scan_connections()
    return scan_connections(GLOBAL_TRACKER)
end

function get_listening_ports(tracker::ConnectionTracker)
    ports = Set{Int}()
    for conn in values(tracker.connections)
        push!(ports, conn.local_port)
    end
    return collect(ports)
end

function get_listening_ports()
    return get_listening_ports(GLOBAL_TRACKER)
end

function monitor_interface(tracker::ConnectionTracker, interface::Symbol)
    bw = get_bandwidth_usage(tracker, interface)
    return Dict{Symbol,Any}(
        :bandwidth_mbps => bw / 1_000_000,
        :active_connections => tracker.stats.connections_current,
        :total_bytes => tracker.stats.bytes_in + tracker.stats.bytes_out,
        :total_packets => tracker.stats.packets_in + tracker.stats.packets_out
    )
end

function monitor_interface(interface::Symbol)
    return monitor_interface(GLOBAL_TRACKER, interface)
end

function analyze_traffic_patterns(tracker::ConnectionTracker)
    conns = get_active_connections(tracker)
    if isempty(conns)
        return Dict{Symbol,Any}()
    end
    
    total_bytes = sum(c -> c.bytes_sent + c.bytes_recv, conns)
    avg_bytes = total_bytes / length(conns)
    ports = [c.local_port for c in conns]
    port_counts = Dict{Int,Int}()
    for p in ports
        port_counts[p] = get(port_counts, p, 0) + 1
    end
    
    return Dict{Symbol,Any}(
        :total_connections => length(conns),
        :total_bytes => total_bytes,
        :average_bytes_per_conn => avg_bytes,
        :top_ports => sort(collect(port_counts), by=last, rev=true)[1:min(5, end)]
    )
end

function analyze_traffic_patterns()
    return analyze_traffic_patterns(GLOBAL_TRACKER)
end

function detect_anomalies(tracker::ConnectionTracker; threshold_factor::Float64=2.0)
    anomalies = String[]
    conns = get_active_connections(tracker)
    
    if isempty(conns)
        return anomalies
    end
    
    median_bytes = sort([c.bytes_sent + c.bytes_recv for c in conns])[div(end, 2)]
    threshold = median_bytes * threshold_factor
    
    for conn in conns
        if conn.bytes_sent + conn.bytes_recv > threshold
            push!(anomalies, "High traffic from $(conn.remote_addr):$(conn.remote_port)")
        end
    end
    
    return anomalies
end

function detect_anomalies(; threshold_factor::Float64=2.0)
    return detect_anomalies(GLOBAL_TRACKER; threshold_factor=threshold_factor)
end

end