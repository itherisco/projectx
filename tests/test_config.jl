#!/usr/bin/env julia
# test_config.jl - Test configuration and mock mode setup
#
# Usage in tests:
#   include("tests/test_config.jl")
#   using .TestConfig
#   
#   if TestConfig.use_mock()
#       # Run with mock daemon
#   else
#     # Require real daemon
#   end

module TestConfig

export use_mock, mock_mode, with_mock_ipc

import DBInterface: prepare, execute, close!

# Check if mock mode is enabled via environment variable
const MOCK_ENABLED = haskey(ENV, "ITHERIS_MOCK_MODE") && ENV["ITHERIS_MOCK_MODE"] in ["1", "true", "yes"]

"""
    use_mock() -> Bool

Check if tests should run in mock mode.
"""
function use_mock()
    MOCK_ENABLED
end

"""
    mock_mode() -> Bool

Alias for use_mock().
"""
mock_mode() = use_mock()

# Include and initialize mock daemon
if use_mock()
    include(joinpath(@__DIR__, "mocks", "MockDaemon.jl"))
    using .MockDaemon
    
    # Mock IPC wrapper
    import DBInterface: prepare, execute, close!
    
    """
        with_mock_ipc(f::Function) -> Any

    Execute function with mock IPC active.
    """
    function with_mock_ipc(f::Function)
        init_mock_daemon()
        try
            return f()
        finally
            shutdown_mock_daemon()
        end
    end
else
    # In non-mock mode, these are no-ops
    function with_mock_ipc(f::Function)
        f()
    end
end

end # module TestConfig