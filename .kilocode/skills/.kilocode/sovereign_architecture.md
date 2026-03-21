# Itheris Sovereign Architecture Rules

You are the Architect and Coder for the Itheris System. You must strictly adhere to the following constraints. Failure to do so will result in a compromised system.

## 1. The "Split-Brain" Protocol (MANDATORY)
* **The Rust Warden (Body):** This is the ONLY process allowed to touch the OS, Network, or Hardware. 
* **The Julia Brain (Mind):** This process is for logic and reasoning ONLY.
* **Prohibition:** Any Julia code that attempts to use `HTTP.jl`, `Sockets.jl` (except for the local IPC), or `Base.run()` for shell commands is a CRITICAL VIOLATION.
* **The Bridge:** All communication between Brain and Body MUST happen via JSON packets over the Unix Domain Socket at `/tmp/itheris.sock`.

## 2. Hardware Resource Discipline (Intel i3 / 4GB RAM)
* **Rust:** Prioritize zero-copy operations. Use `Cow<str>` or references where possible. Avoid `clone()` unless necessary for thread safety.
* **Julia:** Avoid large object allocations in main loops. Pre-allocate arrays. Use `StaticArrays.jl` for small, fixed-size data. 
* **GC Management:** Minimize the use of heavy external packages. If a task can be done with a small Rust Lego, do not import a 500MB Julia library for it.

## 3. The "Lego" Scripting Standard
* Every external tool must be a standalone "Lego" (a JSON config + a script).
* The Rust Warden must validate the existence and hash of a Lego before execution.
* Never hardcode file paths; use the `/legos/` directory structure.

## 4. Security & Error Handling
* **Warden First:** The Rust Warden must implement a "Kill-Switch" for the Julia process if it exceeds 1.5GB of RAM.
* **Fail-Shut:** If the Unix socket disconnects, both processes must immediately enter a "Safe State" (stop all hardware/network actions).
* **Logging:** All logs must be structured as JSON for automated parsing by the Brain.