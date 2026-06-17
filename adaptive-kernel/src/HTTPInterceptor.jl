# HTTPInterceptor.jl - Global HTTP Interception for Air-Gap Security
# When JULIA_OFFLINE is "true", intercepts all outbound HTTP requests
# Only localhost/127.0.0.1 requests are allowed to pass through

module HTTPInterceptor

using HTTP
using Sockets

"""
    is_offline_mode() -> Bool

Check if JULIA_OFFLINE mode is active.
"""
is_offline_mode() = get(ENV, "JULIA_OFFLINE", "false") == "true"

"""
    http_guard(url) -> Bool

Check if a URL is allowed (localhost/loopback) or should be blocked in offline mode.
Returns true if the request is allowed, false if blocked.
"""
function http_guard(url)
    url_str = string(url)
    # In offline mode, only allow localhost/loopback
    if is_offline_mode()
        return contains(url_str, "localhost") || contains(url_str, "127.0.0.1")
    end
    return true
end

"""
    mock_response() -> HTTP.Response

Return a mock HTTP response for blocked requests.
"""
function mock_response()
    return HTTP.Response(200, ["Content-Type" => "application/json"],
                        "{\"status\":\"offline_mock_active\",\"msg\":\"Air-gap active\"}")
end

"""
    _local_request - Make a local HTTP request using raw sockets
    
This is used as a workaround to avoid recursion when calling localhost URLs.
Since we override HTTP.request, calling it would cause infinite recursion.
"""
function _local_request(method::String, url_str::String; kwargs...)
    # Parse URL
    parsed = HTTP.URI(url_str)
    host = if contains(url_str, "localhost")
        "127.0.0.1"  # Use 127.0.0.1 for socket connection
    else
        string(parsed.host)
    end
    # Port is SubString{String} - convert to Int, default to 80/443
    port_str = parsed.port
    port = if !isempty(port_str)
        parse(Int, port_str)
    else
        string(parsed.scheme) == "https" ? 443 : 80
    end
    
    # Connect and make request
    io = Sockets.connect(host, port)
    path = parsed.path
    path = isempty(path) ? "/" : path
    
    # Build HTTP request
    request_line = "$method $path HTTP/1.1\r\n"
    write(io, request_line)
    write(io, "Host: $(parsed.host)\r\n")
    
    # Add custom headers
    if haskey(kwargs, :headers)
        headers = kwargs[:headers]
        if headers !== nothing
            for h in headers
                write(io, "$(h[1]): $(h[2])\r\n")
            end
        end
    end
    
    # Add body for POST
    if haskey(kwargs, :body)
        body = kwargs[:body]
        if body !== nothing
            write(io, "Content-Length: $(length(body))\r\n")
        end
    end
    
    # Add timeout
    timeout = get(kwargs, :connect_timeout, 30.0)
    
    write(io, "Connection: close\r\n")
    write(io, "\r\n")
    
    # Write body if provided
    if haskey(kwargs, :body)
        body = kwargs[:body]
        if body !== nothing
            if body isa String
                write(io, body)
            elseif body isa Vector{UInt8}
                write(io, body)
            end
        end
    end
    flush(io)
    
    # Read response
    response_data = read(io, String)
    close(io)
    
    # Parse response into HTTP.Response
    lines = split(response_data, "\r\n")
    status_line = lines[1]
    status_match = match(r"HTTP/1\.[01] (\d+)", status_line)
    status = status_match !== nothing ? parse(Int, status_match.captures[1]) : 200
    
    # Extract body (after double newline)
    body_start = findfirst(==("\r\n\r\n"), response_data)
    body_start_idx = body_start !== nothing ? first(body_start) + 4 : length(response_data) + 1
    body_content = response_data[nextind(response_data, body_start_idx):end]
    
    # Extract headers
    headers = Pair{String,String}[]
    for line in lines[2:end]
        if isempty(line) || occursin(":", line) === false
            break
        end
        parts = split(line, ":", limit=2)
        if length(parts) == 2
            push!(headers, strip(parts[1]) => strip(parts[2]))
        end
    end
    
    return HTTP.Response(status, headers, body_content)
end

"""
    install_interceptor!()

Install the HTTP interceptor by overriding HTTP methods in the HTTP module.
Call this during initialization to activate air-gap mode.
"""
function install_interceptor!()
    if !is_offline_mode()
        println("[HTTPInterceptor] Offline mode not active - skipping interceptor installation")
        return false
    end
    
    @info "[SECURITY] HTTPInterceptor: Installing global HTTP guards for air-gap mode"
    
    guard = http_guard
    mock_func = mock_response
    uri_type = HTTP.URI
    resp_type = HTTP.Response
    local_request = _local_request
    
    # Inject override methods into HTTP module
    Core.eval(HTTP, quote
        function request(method::String, url::Union{AbstractString, $uri_type}; kwargs...)
            url_str = string(url)
            if !$(guard)(url)
                @warn "[BLOCK] Global Air-Gap intercepted outbound " * method * " request to: " * url_str
                return $(mock_func)()
            end
            # For localhost, use our local_request helper to avoid recursion
            return $_local_request(method, url_str; kwargs...)
        end
        
        function request(method::String, url::Union{AbstractString, $uri_type}, headers; kwargs...)
            url_str = string(url)
            if !$(guard)(url)
                @warn "[BLOCK] Global Air-Gap intercepted outbound " * method * " request to: " * url_str
                return $(mock_func)()
            end
            return $_local_request(method, url_str; headers=headers, kwargs...)
        end
        
        function request(method::String, url::Union{AbstractString, $uri_type}, headers, body; kwargs...)
            url_str = string(url)
            if !$(guard)(url)
                @warn "[BLOCK] Global Air-Gap intercepted outbound " * method * " request to: " * url_str
                return $(mock_func)()
            end
            return $_local_request(method, url_str; headers=headers, body=body, kwargs...)
        end
        
        function get(url::Union{AbstractString, $uri_type}; kwargs...)
            url_str = string(url)
            if !$(guard)(url)
                @warn "[BLOCK] Global Air-Gap intercepted outbound GET request to: " * url_str
                return $(mock_func)()
            end
            return $_local_request("GET", url_str; kwargs...)
        end
        
        function get(url::Union{AbstractString, $uri_type}, headers; kwargs...)
            url_str = string(url)
            if !$(guard)(url)
                @warn "[BLOCK] Global Air-Gap intercepted outbound GET request to: " * url_str
                return $(mock_func)()
            end
            return $_local_request("GET", url_str; headers=headers, kwargs...)
        end
        
        function post(url::Union{AbstractString, $uri_type}; kwargs...)
            url_str = string(url)
            if !$(guard)(url)
                @warn "[BLOCK] Global Air-Gap intercepted outbound POST request to: " * url_str
                return $(mock_func)()
            end
            return $_local_request("POST", url_str; kwargs...)
        end
        
        function post(url::Union{AbstractString, $uri_type}, headers; kwargs...)
            url_str = string(url)
            if !$(guard)(url)
                @warn "[BLOCK] Global Air-Gap intercepted outbound POST request to: " * url_str
                return $(mock_func)()
            end
            return $_local_request("POST", url_str; headers=headers, kwargs...)
        end
        
        function post(url::Union{AbstractString, $uri_type}, headers, body; kwargs...)
            url_str = string(url)
            if !$(guard)(url)
                @warn "[BLOCK] Global Air-Gap intercepted outbound POST request to: " * url_str
                return $(mock_func)()
            end
            return $_local_request("POST", url_str; headers=headers, body=body, kwargs...)
        end
    end)
    
    return true
end

# Alias for backward compatibility
install_interceptor() = install_interceptor!()

export is_offline_mode, http_guard, mock_response, install_interceptor, install_interceptor!

end # module