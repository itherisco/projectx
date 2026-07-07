#!/usr/bin/env julia
# ============================================================================
# SubdomainEnumerator.jl - DNS Enumeration for Bug Bounty Reconnaissance
# ============================================================================
#
# Multi-source subdomain discovery combining passive and active techniques.
#
# Techniques:
# 1. Certificate Transparency logs (crt.sh)
# 2. DNS brute forcing with wordlists
# 3. Common subdomain permutation
#
# Features:
# - crt.sh integration (no API key required)
# - Concurrent DNS resolution
# - Configurable wordlist limits
# - Result deduplication
#
# Usage:
#   include("legos/SubdomainEnumerator.jl")
#   using .SubdomainEnumerator
#
#   # Basic enumeration
#   subs = enumerate_subdomains("example.com")
#
#   # With custom wordlist
#   subs = enumerate_subdomains("target.com"; 
#           wordlist_path="/path/to/wordlist.txt")
#
# ============================================================================

module SubdomainEnumerator

using Sockets, HTTP, JSON, Dates

# Use ScopeValidator from Main scope (loaded before this module)
import Main.ScopeValidator: validate_target, enforce_local_only

export enumerate_subdomains, brute_subdomains, check_dns, run_claw

# Default wordlist - top 1000 common subdomains
const DEFAULT_WORDLIST = [
    "www", "mail", "ftp", "localhost", "admin", "webmail", "secure", 
    "vpn", "api", "dev", "staging", "test", "portal", "ns1", "ns2",
    "shop", "blog", "support", "help", "remote", "server", "host",
    "mx", "pop", "imap", "smtp", "search", "cdn", "static", "media",
    "img", "images", "app", "mobile", "beta", "alpha", "demo", "old",
    "new", "v1", "v2", "v3", "api-v1", "api-v2", "gateway", "graphql",
    "rest", "ws", "socket", "io", "assets", "download", "upload",
    "files", "docs", "documentation", "wiki", "kb", "status", "monitor",
    "monitoring", "log", "logs", "analytics", "stats", "metrics",
    "grafana", "prometheus", "kibana", "elastic", "db", "database",
    "mysql", "postgres", "redis", "mongo", "mongodb", "elasticsearch",
    "jenkins", "ci", "build", "deploy", "gitlab", "github", "git",
    "docker", "kubernetes", "k8s", "swarm", "rancher", "consul",
    "vault", "ansible", "puppet", "chef", "salt", "terraform",
    "aws", "azure", "gcp", "cloud", "s3", "bucket", "storage",
    "backup", "archive", "snapshot", "bak", "old", "legacy",
    "internal", "intranet", "extranet", "corp", "corporate",
    "hr", "finance", "accounting", "payroll", "billing", "invoice",
    "sales", "marketing", "crm", "support", "helpdesk", "ticket",
    "forum", "community", "chat", "live", "video", "stream",
    "conference", "meet", "zoom", "teams", "slack", "discord",
    "webinar", "training", "learn", "edu", "education", "academy",
    "careers", "jobs", "hire", "apply", "join", "team",
    "about", "contact", "info", "legal", "privacy", "terms",
    "security", "sec", "pentest", "audit", "compliance", "soc2",
    "gdpr", "hipaa", "pci", "ssl", "tls", "cert", "certificate",
    "ca", "pki", "auth", "login", "signin", "sso", "oauth",
    "oidc", "saml", "ldap", "ad", "directory", "identity",
    "user", "users", "account", "accounts", "profile", "profiles",
    "dashboard", "panel", "cp", "control", "manage", "administrator",
    "root", "superuser", "su", "sudo", "wheel", "ops", "devops",
    "sre", "sysadmin", "adminer", "phpmyadmin", "pma", "myadmin",
    "webmin", "cpanel", "whm", "plesk", "directadmin", "vesta",
    "webpanel", "vps", "vm", "host", "hosting", "server", "srv",
    "node", "nodes", "worker", "workers", "slave", "slaves",
    "master", "primary", "secondary", "replica", "mirror", "clone",
    "staging", "stage", "dev", "develop", "development", "test",
    "testing", "qa", "uat", "preprod", "prod", "production", "live",
    "www1", "www2", "www3", "mail1", "mail2", "ftp1", "ftp2",
    "ns1", "ns2", "ns3", "ns4", "dns1", "dns2", "mx1", "mx2",
    "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m",
    "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z",
    "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10",
    "01", "02", "03", "04", "05", "06", "07", "08", "09",
    "00", "000", "001", "002", "003", "004", "005", "006", "007", "008", "009",
    "100", "101", "102", "200", "201", "202", "300", "301", "302", "400", "401", "403", "404", "500", "501", "502", "503",
    "app", "apps", "application", "applications", "client", "clients",
    "service", "services", "svc", "microservice", "microservices",
    "function", "functions", "lambda", "faas", "worker", "workers",
    "job", "jobs", "task", "tasks", "queue", "queues", "topic", "topics",
    "event", "events", "bus", "message", "messages", "notification", "notifications",
    "alert", "alerts", "warning", "warnings", "error", "errors", "debug",
    "trace", "info", "log", "logs", "logging", "logger",
    "config", "conf", "configuration", "settings", "prefs", "preferences",
    "env", "environment", "var", "vars", "variable", "variables",
    "secret", "secrets", "key", "keys", "token", "tokens", "password", "passwords",
    "credential", "credentials", "cert", "certs", "certificate", "certificates",
    "ca", "root", "intermediate", "chain", "bundle",
    "pkcs12", "p12", "pfx", "pem", "crt", "cer", "der", "key",
    "jks", "keystore", "truststore", "wallet",
    "proxy", "proxies", "cache", "caches", "cdn", "edge", "fastly", "cloudflare", "akamai",
    "route53", "dns", "ns", "nameserver", "nameservers",
    "whois", "rdap", "arin", "ripe", "apnic", "lacnic", "afrinic",
    "arin", "bgp", "asn", "peering", "ix", "ixp",
    "spf", "dkim", "dmarc", "mx", "mail", "email", "smtp", "pop", "imap",
    "list", "lists", "mailing", "newsletter", "marketing", "campaign",
    "survey", "poll", "vote", "feedback", "review", "reviews", "rating", "ratings",
    "api", "apis", "rest", "graphql", "grpc", "soap", "xmlrpc", "jsonrpc", "websocket", "ws", "wss",
    "swagger", "openapi", "postman", "insomnia", "apidocs", "docs", "documentation",
    "spec", "specs", "specification", "schema", "schemas",
    "health", "ping", "ready", "readyz", "live", "livez", "status", "check",
    "metrics", "prometheus", "grafana", "datadog", "newrelic", "sentry", "bugsnag",
    "trace", "tracing", "jaeger", "zipkin", "xray", "cloudwatch", "stackdriver", "logging",
    "error", "exception", "crash", "bug", "issue", "ticket", "report",
    "feedback", "support", "help", "faq", "helpdesk", "contact", "contacts",
    "chat", "livechat", "chatbot", "bot", "bots", "agent", "agents", "assistant", "assistants",
    "ai", "ml", "machinelearning", "deep", "deep-learning", "neural", "neuralnet", "neuralnetwork",
    "model", "models", "inference", "predict", "prediction", "classify", "classification",
    "recognize", "recognition", "detect", "detection", "identify", "identification",
    "ocr", "vision", "image", "images", "img", "photo", "photos", "picture", "pictures",
    "video", "videos", "stream", "streaming", "live", "broadcast", "webcam", "camera",
    "audio", "sound", "music", "podcast", "radio", "voice", "speech", "tts", "stt", "asr",
    "game", "games", "gaming", "play", "player", "players", "score", "scores", "leaderboard",
    "tournament", "competition", "match", "matches", "round", "rounds", "season", "seasons",
    "sport", "sports", "team", "teams", "club", "clubs", "league", "leagues", "division",
    "finance", "financial", "money", "payment", "payments", "pay", "checkout", "cart", "basket",
    "order", "orders", "purchase", "purchases", "buy", "buying", "shop", "shopping", "store",
    "product", "products", "item", "items", "sku", "inventory", "stock", "warehouse",
    "price", "prices", "pricing", "cost", "costs", "fee", "fees", "charge", "charges",
    "discount", "discounts", "coupon", "coupons", "promo", "promotion", "promotions", "sale", "sales",
    "tax", "taxes", "vat", "gst", "duty", "duties", "tariff", "tariffs",
    "shipping", "delivery", "ship", "shipment", "tracking", "track", "logistics", "freight",
    "return", "returns", "refund", "refunds", "exchange", "exchanges", "warranty", "warranties",
    "subscribe", "subscription", "subscriptions", "membership", "memberships", "plan", "plans",
    "billing", "invoice", "invoices", "receipt", "receipts", "statement", "statements",
    "account", "accounts", "balance", "balances", "transaction", "transactions", "transfer", "transfers",
    "deposit", "deposits", "withdrawal", "withdrawals", "withdraw", "loan", "loans", "credit", "credits",
    "debit", "debits", "card", "cards", "giftcard", "giftcards", "voucher", "vouchers", "gift", "gifts",
    "loyalty", "reward", "rewards", "point", "points", "mile", "miles", "cashback", "cash", "back",
    "wallet", "wallets", "crypto", "cryptocurrency", "bitcoin", "btc", "ethereum", "eth",
    "blockchain", "nft", "nfts", "token", "tokens", "coin", "coins", "defi", "dao", "web3",
    "metaverse", "virtual", "vr", "ar", "augmented", "mixed", "mr", "xr", "extended",
    "3d", "model", "models", "mesh", "meshes", "texture", "textures", "material", "materials",
    "animation", "animations", "rig", "rigs", "skeleton", "skeletons", "bone", "bones",
    "particle", "particles", "effect", "effects", "vfx", "shader", "shaders", "material", "materials",
    "render", "renders", "rendering", "raytrace", "raytracing", "path", "pathtrace", "pathtracing",
    "light", "lights", "lighting", "shadow", "shadows", "ambient", "occlusion", "ao",
    "global", "illumination", "gi", "radiosity", "photon", "photons", "caustic", "caustics",
    "subsurface", "scattering", "sss", "volume", "volumes", "volumetric", "fog", "mist", "haze",
    "sky", "atmosphere", "atmospheric", "scattering", "mie", "rayleigh", "phase", "function",
    "weather", "climate", "meteorology", "forecast", "prediction", "radar", "satellite",
    "map", "maps", "mapping", "gis", "geographic", "information", "system", "gps", "location", "locations",
    "place", "places", "venue", "venues", "poi", "point", "interest", "destination", "destinations",
    "route", "routes", "direction", "directions", "navigation", "nav", "turn", "turns", "by", "turn",
    "street", "streets", "road", "roads", "highway", "highways", "freeway", "freeways", "motorway", "motorways",
    "interstate", "interstates", "route", "routes", "trail", "trails", "path", "paths", "way", "ways",
    "address", "addresses", "geocode", "geocoding", "reverse", "lat", "long", "latitude", "longitude",
    "elevation", "altitude", "height", "depth", "terrain", "topography", "relief", "dem", "digital",
    "model", "elevation", "srtm", "aster", "gdem", "lidar", "point", "cloud", "pcl", "scan", "scans",
    "survey", "surveys", "measurement", "measurements", "observation", "observations", "data", "dataset", "datasets"
]

"""
    enumerate_subdomains(domain; wordlist_path, use_crtsh, use_brute)

Multi-source subdomain enumeration.

# Arguments
- `domain::String`: Target domain (e.g., "example.com")
- `wordlist_path::String`: Path to custom wordlist file (optional)
- `use_crtsh::Bool`: Query certificate transparency logs (default: true)
- `use_brute::Bool`: DNS brute forcing (default: true)
- `brute_limit::Int`: Max wordlist entries to test (default: 1000)

# Returns
- `Vector{String}`: Unique discovered subdomains

# Example
```julia
subs = enumerate_subdomains("hackerone.com")
# Returns: ["www.hackerone.com", "api.hackerone.com", ...]
```
"""
function enumerate_subdomains(domain::String;
        wordlist_path::Union{String, Nothing}=nothing,
        use_crtsh::Bool=true,
        use_brute::Bool=true,
        brute_limit::Int=1000)
    
    # Validate target scope first
    result = validate_target(domain)
    if !result.allowed
        @error "[SubdomainEnumerator] Domain blocked by scope validation: $(result.reason)"
        return String[]
    end
    
    subdomains = Set{String}()
    
    println("[*] Enumerating subdomains for: $domain")
    
    # 1. Certificate Transparency logs (only if external connections allowed)
    if use_crtsh
        # Check if we can reach external services
        if !enforce_local_only()
            println("  [+] Querying certificate transparency logs...")
            crtsh_results = query_crtsh(domain)
            for sub in crtsh_results
                push!(subdomains, sub)
            end
            println("  [+] Found $(length(crtsh_results)) subdomains from CT logs")
        else
            println("  [!] Skipping crt.sh - external connections blocked (strict mode)")
        end
    end
    
    # 2. DNS brute force
    if use_brute
        println("  [+] Starting DNS brute force...")
        
        # Load wordlist
        wordlist = if wordlist_path !== nothing && isfile(wordlist_path)
            readlines(wordlist_path)[1:min(brute_limit, end)]
        else
            DEFAULT_WORDLIST[1:min(brute_limit, end)]
        end
        
        brute_results = brute_subdomains(domain, wordlist)
        for sub in brute_results
            push!(subdomains, sub)
        end
        println("  [+] Found $(length(brute_results)) subdomains via brute force")
    end
    
    # 3. Add common subdomains
    common_subs = ["www", "mail", "ftp", "admin", "api", "blog", "shop", "dev", "staging", "test"]
    for sub in common_subs
        full = "$sub.$domain"
        # Validate scope before DNS check
        if validate_target(full).allowed && check_dns(full)
            push!(subdomains, full)
        end
    end
    
    results = sort(collect(subdomains))
    println("[*] Total unique subdomains found: $(length(results))")
    
    return results
end

"""
    query_crtsh(domain)

Query crt.sh (Certificate Transparency logs) for subdomains.
"""
function query_crtsh(domain::String)::Vector{String}
    subdomains = Set{String}()
    
    # SECURITY: Gate external enumeration behind ITHERIS_DISABLE_OFFENSIVE flag
    offensive_disabled = lowercase(get(ENV, "ITHERIS_DISABLE_OFFENSIVE", "true")) in ["1", "true", "yes"]
    if enforce_local_only() || offensive_disabled
        @info "[SubdomainEnumerator] External enumeration disabled (local-only or ITHERIS_DISABLE_OFFENSIVE)"
        return collect(subdomains)
    end
    
    try
        # crt.sh JSON API
        url = "https://crt.sh/?q=%25.$domain&output=json"
        resp = HTTP.get(url, readtimeout=30)
        
        if resp.status == 200
            data = JSON.parse(String(resp.body))
            
            for entry in data
                name = get(entry, "name_value", "")
                # Split multi-line entries
                for sub in split(name, "\n")
                    sub = strip(sub)
                    if occursin(domain, sub) && !isempty(sub)
                        # Clean wildcard
                        sub = replace(sub, r"^\*\." => "")
                        push!(subdomains, sub)
                    end
                end
            end
        end
    catch e
        @warn "Certificate transparency lookup failed: $e"
    end
    
    return collect(subdomains)
end

"""
    brute_subdomains(domain, wordlist)

Brute force subdomains using wordlist.
"""
function brute_subdomains(domain::String, wordlist::Vector{String})::Vector{String}
    found = String[]
    
    # Process in parallel chunks
    chunk_size = 100
    for chunk in Iterators.partition(wordlist, chunk_size)
        tasks = map(chunk) do word
            @async begin
                subdomain = "$word.$domain"
                # Validate scope before DNS check
                if validate_target(subdomain).allowed && check_dns(subdomain)
                    println("    [FOUND] $subdomain")
                    return subdomain
                end
                return nothing
            end
        end
        
        results = fetch.(tasks)
        for r in results
            r !== nothing && push!(found, r)
        end
    end
    
    return found
end

"""
    check_dns(hostname)

Check if hostname resolves (exists).
"""
function check_dns(hostname::String)::Bool
    try
        getaddrinfo(hostname)
        return true
    catch
        return false
    end
end

# ============================================================================
# OpenClaw Interface
# ============================================================================

"""
    run_claw(task, token)

Standard Claw entry point.

# Task Parameters
- `domain` (required): Target domain to enumerate
- `wordlist`: Path to custom wordlist (optional)
- `use_crtsh`: Enable CT log search (default: true)
- `use_brute`: Enable DNS brute force (default: true)
- `brute_limit`: Max wordlist entries (default: 1000)
"""
function run_claw(task, token)
    domain = get(task, :domain, get(task, "domain", ""))
    isempty(domain) && error("SubdomainEnumerator requires task.domain")
    
    wordlist = get(task, :wordlist, get(task, "wordlist", nothing))
    use_crtsh = get(task, :use_crtsh, get(task, "use_crtsh", true))
    use_brute = get(task, :use_brute, get(task, "use_brute", true))
    limit = get(task, :brute_limit, get(task, "brute_limit", 1000))
    
    subdomains = enumerate_subdomains(domain;
        wordlist_path=wordlist,
        use_crtsh=use_crtsh,
        use_brute=use_brute,
        brute_limit=limit
    )
    
    return Dict{String,Any}(
        "domain" => domain,
        "subdomains" => subdomains,
        "count" => length(subdomains),
        "scan_time" => Dates.now()
    )
end

end # module SubdomainEnumerator
