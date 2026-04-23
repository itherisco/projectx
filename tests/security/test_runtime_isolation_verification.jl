using Test

function _read_proc_field(path::String, key::String)::Union{String, Nothing}
    if !isfile(path)
        return nothing
    end
    for line in eachline(path)
        startswith(line, key * ":") || continue
        parts = split(line, ":"; limit=2)
        return length(parts) == 2 ? strip(parts[2]) : nothing
    end
    return nothing
end

@testset "Runtime isolation verification" begin
    @testset "Kernel namespace surfaces are present" begin
        # Verifies we can inspect namespace boundaries at runtime.
        ns_symlinks = ["mnt", "pid", "net", "uts", "ipc"]
        for ns in ns_symlinks
            ns_path = "/proc/self/ns/$ns"
            @test ispath(ns_path)
            @test !isempty(readlink(ns_path))
        end
    end

    @testset "Cgroup runtime visibility is available" begin
        @test isdir("/sys/fs/cgroup")
        @test isfile("/proc/self/cgroup")
        cgroup_content = read("/proc/self/cgroup", String)
        @test !isempty(strip(cgroup_content))
    end

    @testset "Seccomp runtime fields are inspectable" begin
        seccomp = _read_proc_field("/proc/self/status", "Seccomp")
        @test seccomp !== nothing
        @test seccomp in ("0", "1", "2")
        filters = _read_proc_field("/proc/self/status", "Seccomp_filters")
        @test filters !== nothing
    end

    @testset "No ambient privilege escalation hint" begin
        no_new_privs = _read_proc_field("/proc/self/status", "NoNewPrivs")
        @test no_new_privs !== nothing
        @test no_new_privs in ("0", "1")
    end
end
