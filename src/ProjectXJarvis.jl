module ProjectXJarvis
    export boot_kernel

    """
        boot_kernel()

    Bootstraps the ITHERIS Adaptive Kernel by including the main entry point.
    This provides a standard Julia package interface for the kernel.
    """
    function boot_kernel()
        include("../adaptive-kernel/run.jl")
    end
end