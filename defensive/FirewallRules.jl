module FirewallRules

using Sockets: IPAddr, IPv4, IPv6

export Blocklist, FirewallRule, RuleAction, RuleProtocol
export block_ip, unblock_ip, allow_port, deny_port, list_rules, flush_rules
export add_rule, remove_rule, enable_iptables, enable_nftables
export get_blocked_ips, is_ip_blocked, create_default_rules

abstract type RuleAction end
struct Accept <: RuleAction end
struct Drop <: RuleAction end
struct Reject <: RuleAction end

abstract type RuleProtocol end
struct TCP <: RuleProtocol end
struct UDP <: RuleProtocol end
struct AnyProto <: RuleProtocol end

mutable struct FirewallRule
    chain::String
    protocol::RuleProtocol
    port::Union{Int,Nothing}
    source::Union{IPAddr,Nothing}
    target::RuleAction
    description::String
    priority::Int
end

mutable struct Blocklist
    ips::Set{IPAddr}
    blocked_ports::Set{Int}
    rules::Vector{FirewallRule}
    backend::Symbol  # :iptables or :nftables
    
    Blocklist() = new(Set{IPAddr}(), Set{Int}(), FirewallRule[], :iptables)
end

const GLOBAL_BLOCKLIST = Blocklist()

function block_ip(bl::Blocklist, ip::IPAddr; description::String="AI assistant blocked")
    push!(bl.ips, ip)
    return true
end

function block_ip(ip::IPAddr; description::String="AI assistant blocked")
    return block_ip(GLOBAL_BLOCKLIST, ip; description=description)
end

function unblock_ip(bl::Blocklist, ip::IPAddr)
    delete!(bl.ips, ip)
    return true
end

function unblock_ip(ip::IPAddr)
    return unblock_ip(GLOBAL_BLOCKLIST, ip)
end

function is_ip_blocked(bl::Blocklist, ip::IPAddr)
    return ip in bl.ips
end

function is_ip_blocked(ip::IPAddr)
    return is_ip_blocked(GLOBAL_BLOCKLIST, ip)
end

function allow_port(bl::Blocklist, port::Int, proto::RuleProtocol=TCP(); description::String="AI assistant allowed")
    rule = FirewallRule("INPUT", proto, port, nothing, Accept(), description, 100)
    push!(bl.rules, rule)
    return rule
end

function allow_port(port::Int, proto::RuleProtocol=TCP(); description::String="AI assistant allowed")
    return allow_port(GLOBAL_BLOCKLIST, port, proto; description=description)
end

function deny_port(bl::Blocklist, port::Int, proto::RuleProtocol=TCP(); description::String="AI assistant denied")
    rule = FirewallRule("INPUT", proto, port, nothing, Drop(), description, 100)
    push!(bl.rules, rule)
    return rule
end

function deny_port(port::Int, proto::RuleProtocol=TCP(); description::String="AI assistant denied")
    return deny_port(GLOBAL_BLOCKLIST, port, proto; description=description)
end

function add_rule(bl::Blocklist, chain::String, action::RuleAction, protocol::RuleProtocol, 
                  port::Union{Int,Nothing}=nothing, source::Union{IPAddr,Nothing}=nothing;
                  priority::Int=100, description::String="")
    rule = FirewallRule(chain, protocol, port, source, action, description, priority)
    push!(bl.rules, rule)
    return rule
end

function add_rule(chain::String, action::RuleAction, protocol::RuleProtocol,
                  port::Union{Int,Nothing}=nothing, source::Union{IPAddr,Nothing}=nothing;
                  priority::Int=100, description::String="")
    return add_rule(GLOBAL_BLOCKLIST, chain, action, protocol, port, source; 
                    priority=priority, description=description)
end

function remove_rule(bl::Blocklist, index::Int)
    if 1 <= index <= length(bl.rules)
        return splice!(bl.rules, index)
    end
    return nothing
end

function remove_rule(index::Int)
    return remove_rule(GLOBAL_BLOCKLIST, index)
end

function list_rules(bl::Blocklist)
    return sort(bl.rules, by=r -> r.priority)
end

function list_rules()
    return list_rules(GLOBAL_BLOCKLIST)
end

function get_blocked_ips(bl::Blocklist)
    return collect(bl.ips)
end

function get_blocked_ips()
    return get_blocked_ips(GLOBAL_BLOCKLIST)
end

function flush_rules(bl::Blocklist)
    empty!(bl.rules)
    empty!(bl.blocked_ports)
    return true
end

function flush_rules()
    return flush_rules(GLOBAL_BLOCKLIST)
end

function enable_iptables(bl::Blocklist)
    bl.backend = :iptables
    return true
end

function enable_iptables()
    return enable_iptables(GLOBAL_BLOCKLIST)
end

function enable_nftables(bl::Blocklist)
    bl.backend = :nftables
    return true
end

function enable_nftables()
    return enable_nftables(GLOBAL_BLOCKLIST)
end

function create_default_rules(bl::Blocklist)
    add_rule(bl, "INPUT", Drop(), AnyProto(); priority=1, description="Default deny all")
    allow_port(bl, 22, TCP(); description="SSH access")
    return true
end

function create_default_rules()
    return create_default_rules(GLOBAL_BLOCKLIST)
end

function generate_iptables_commands(bl::Blocklist)
    commands = String[]
    for rule in bl.rules
        cmd = "iptables -I $(rule.chain) "
        proto_str = rule.protocol isa TCP ? "tcp" : (rule.protocol isa UDP ? "udp" : "")
        if !isempty(proto_str)
            cmd *= "-p $proto_str "
        end
        if rule.port !== nothing
            cmd *= "--dport $(rule.port) "
        end
        if rule.source !== nothing
            cmd *= "-s $(rule.source) "
        end
        target_str = rule.target isa Accept ? "ACCEPT" : (rule.target isa Drop ? "DROP" : "REJECT")
        cmd *= "-j $target_str"
        push!(commands, cmd)
    end
    for ip in bl.ips
        push!(commands, "iptables -I INPUT -s $ip -j DROP")
    end
    return commands
end

end