using Test

# This shim validates the resolver contract used by capability modules
# without importing HTTP-related dependencies from SafeHTTPRequest.
include("../kernel/ipc/RustIPC.jl")
using .RustIPC

function _resolve_libitheris_like_capability(have_rustipc::Bool)::String
    if have_rustipc
        return getfield(RustIPC, :LIBITHERIS)
    end
    return get(ENV, "ITHERIS_LIB_PATH", "libitheris")
end

@testset "LIBITHERIS resolver shim" begin
    prev = get(ENV, "ITHERIS_LIB_PATH", nothing)
    try
        @test _resolve_libitheris_like_capability(true) == RustIPC.LIBITHERIS

        ENV["ITHERIS_LIB_PATH"] = "/tmp/custom/libitheris.so"
        @test _resolve_libitheris_like_capability(false) == "/tmp/custom/libitheris.so"

        delete!(ENV, "ITHERIS_LIB_PATH")
        @test _resolve_libitheris_like_capability(false) == "libitheris"
    finally
        if prev === nothing
            if haskey(ENV, "ITHERIS_LIB_PATH")
                delete!(ENV, "ITHERIS_LIB_PATH")
            end
        else
            ENV["ITHERIS_LIB_PATH"] = prev
        end
    end
end
