using Pkg

# Core packages required by ITHERIS brain and cognitive system
core_packages = [
    "Distributions",
    "Flux",
    "Functors",
    "Dates",
    "UUIDs",
    "LinearAlgebra",
    "Printf",
    "Random",
    "Statistics",
    "Test",  # Required for test suites
]

# Additional packages for adaptive-kernel
adaptive_packages = [
    "ArgParse",
    "HTTP",
    "JSON",
    "JSON3",
    "SQLite",
    "DataFrames",
    "DBInterface",
    "StatsBase",
    "ZMQ",
    "WebSockets",
    "WAV",
    "PortAudio",
    "Nettle",
    "Parameters",
    "URIs",
    "Base64",
    "SHA",
    "Sockets",
    "Logging",
]

# Optional packages for advanced features
optional_packages = [
    "Zygote",  # Automatic differentiation
]

println("Installing core Julia dependencies...")
Pkg.add(core_packages)

println("Installing adaptive-kernel dependencies...")
Pkg.add(adaptive_packages)

println("Installing optional packages (may take longer)...")
try
    Pkg.add(optional_packages)
    println("  ✓ Optional packages installed")
catch e
    println("  ⚠ Optional packages failed to install (non-critical): $e")
end

println("\n✅ Julia dependencies installation complete")
println("\nNote: Some packages may require system dependencies.")
println("If installation fails for specific packages, install them manually using Pkg.add(\"PackageName\")")
