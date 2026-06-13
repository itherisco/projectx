//! # Local-Only Policy Enforcement
//!
//! This module implements strict local-only constraints for the ITHERIS system,
//! preventing external network access and enforcing resource limits to prevent
//! OOM-induced SIGKILL signals.

use std::process::Command;

/// Configuration for local-only policy enforcement
#[derive(Debug, Clone)]
pub struct LocalPolicyConfig {
    pub enabled: bool,
    pub memory_limit_mb: u64,
    pub cpu_limit_percent: f64,
    pub network_isolated: bool,
    pub block_external_network: bool,
    pub allow_gateway_network: bool,
}

impl Default for LocalPolicyConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            memory_limit_mb: 2048,
            cpu_limit_percent: 50.0,
            network_isolated: false,
            block_external_network: true,
            allow_gateway_network: true,
        }
    }
}

/// Apply local-only constraints to current process
pub fn apply_local_policy(config: &LocalPolicyConfig) -> Result<(), String> {
    if !config.enabled {
        log::info!("Local-only policy is disabled");
        return Ok(());
    }

    log::info!("Applying local-only policy constraints...");

    // Apply memory limits via cgroups
    apply_memory_limits(config.memory_limit_mb)?;

    // Apply CPU limits via cgroups
    apply_cpu_limits(config.cpu_limit_percent)?;

    // Block external network if requested
    if config.block_external_network {
        block_external_network(config.allow_gateway_network)?;
    }

    Ok(())
}

/// Apply memory limits using cgroups v2
fn apply_memory_limits(memory_mb: u64) -> Result<(), String> {
    let cgroup_path = format!("/sys/fs/cgroup/julia_brain_vm");
    
    // Create cgroup if needed
    if !std::path::Path::new(&cgroup_path).exists() {
        std::fs::create_dir(&cgroup_path)
            .map_err(|e| format!("Failed to create cgroup: {}", e))?;
    }

    // Set memory max
    let memory_bytes = memory_mb * 1024 * 1024;
    std::fs::write(
        format!("{}/memory.max", cgroup_path),
        memory_bytes.to_string()
    ).map_err(|e| format!("Failed to set memory limit: {}", e))?;

    // Enable OOM group killing
    std::fs::write(
        format!("{}/memory.oom.group", cgroup_path),
        "1"
    ).map_err(|e| format!("Failed to set OOM group: {}", e))?;

    log::info!("Memory limit set to {}MB", memory_mb);
    Ok(())
}

/// Apply CPU limits using cgroups v2
fn apply_cpu_limits(cpu_percent: f64) -> Result<(), String> {
    let cgroup_path = "/sys/fs/cgroup/julia_brain_vm";
    
    let quota = (cpu_percent * 10000.0) as u64; // Convert to cgroup format
    std::fs::write(
        format!("{}/cpu.max", cgroup_path),
        format!("{} 100000", quota)
    ).map_err(|e| format!("Failed to set CPU limit: {}", e))?;

    log::info!("CPU limit set to {}%", cpu_percent);
    Ok(())
}

/// Block external network access via iptables
/// 
/// Note: iptables rules apply globally. For per-process control, the gateway must run
/// separately from the daemon, or use the owner match module with specific PID targeting.
/// Current implementation assumes daemon and gateway are isolated processes.
fn block_external_network(allow_gateway: bool) -> Result<(), String> {
    // Check if current process is gateway or Julia Brain
    let is_gateway = allow_gateway && is_current_process_gateway();
    let is_julia = is_current_process_julia();

    if is_gateway {
        log::info!("Gateway process detected - applying restricted network rules (ports 80/443 only)");
        apply_gateway_network_rules()?;
        return Ok(());
    }

    if is_julia {
        log::info!("Julia Brain process detected - blocking all external network access");
    }

    // For all non-gateway processes, apply full block
    apply_full_network_block()?;
    Ok(())
}

/// Apply port-restricted rules for gateway processes (ports 80/443 allowed)
/// Uses owner match to restrict rules to current process UID
fn apply_gateway_network_rules() -> Result<(), String> {
    let output = Command::new("iptables")
        .args(&["-L", "OUTPUT", "-n"])
        .output()
        .map_err(|e| format!("Failed to check iptables: {}", e))?;

    let rules = String::from_utf8_lossy(&output.stdout);
    
    if rules.contains("ITHERIS_GATEWAY_ALLOWED") {
        log::info!("Gateway iptables rules already applied");
        return Ok(());
    }

    // Allow gateway ports 80 and 443 (restricted to current process UID)
    // Note: For PID-specific control, use --pid-owner instead of --uid-owner
    let uid = unsafe { libc::getuid() };
    let _ = Command::new("iptables")
        .args(&["-A", "OUTPUT", "-m", "owner", "--uid-owner", &uid.to_string(), "-p", "tcp", "--dport", "80", "-j", "ACCEPT", "-m", "comment", "--comment", "ITHERIS_GATEWAY_ALLOWED"])
        .status();

    let _ = Command::new("iptables")
        .args(&["-A", "OUTPUT", "-m", "owner", "--uid-owner", &uid.to_string(), "-p", "tcp", "--dport", "443", "-j", "ACCEPT", "-m", "comment", "--comment", "ITHERIS_GATEWAY_ALLOWED"])
        .status();

    // Ensure rules are ordered: ACCEPT rules before REJECT
    // Block all other external TCP for this UID (only if not already blocked)
    if !rules.contains("ITHERIS_GATEWAY_RESTRICTED") {
        let _ = Command::new("iptables")
            .args(&["-A", "OUTPUT", "-m", "owner", "--uid-owner", &uid.to_string(), "-p", "tcp", "-j", "REJECT", "--reject-with", "icmp-port-unreachable", "-m", "comment", "--comment", "ITHERIS_GATEWAY_RESTRICTED"])
            .status();
    }

    log::info!("Gateway network rules applied - ports 80/443 allowed");
    Ok(())
}

/// Apply full network block (all ports) for non-gateway processes
fn apply_full_network_block() -> Result<(), String> {
    let output = Command::new("iptables")
        .args(&["-L", "OUTPUT", "-n"])
        .output()
        .map_err(|e| format!("Failed to check iptables: {}", e))?;

    let rules = String::from_utf8_lossy(&output.stdout);
    
    // Check if our rules exist
    if rules.contains("ITHERIS_LOCAL_ONLY") {
        log::info!("Local-only iptables rules already applied");
        return Ok(());
    }

    // Block all external TCP ports with ITHERIS_LOCAL_ONLY marker
    // Note: For per-process granular control, use: -m owner --uid-owner <uid> or --pid-owner
    let _ = Command::new("iptables")
        .args(&["-A", "OUTPUT", "-p", "tcp", "-j", "REJECT", "--reject-with", "icmp-port-unreachable", "-m", "comment", "--comment", "ITHERIS_LOCAL_ONLY"])
        .status();

    log::info!("External network blocked - all TCP connections rejected");
    Ok(())
}

/// Check if current process is a Julia Brain process
fn is_current_process_julia() -> bool {
    // Check /proc/self/cmdline for Julia indicators
    if let Ok(cmdline) = std::fs::read_to_string("/proc/self/cmdline") {
        let cmdline_lower = cmdline.to_lowercase();
        // Check for julia or julia_brain patterns
        if cmdline_lower.contains("julia") || cmdline_lower.contains("julia_brain") {
            return true;
        }
        // Also check for Brain processes by checking argv
        if cmdline_lower.contains("brain") {
            return true;
        }
    }

    // Check executable name
    if let Ok(cmd) = std::env::current_exe() {
        let cmd_str = cmd.to_string_lossy().to_lowercase();
        if cmd_str.contains("julia") || cmd_str.contains("brain") {
            return true;
        }
    }

    false
}

/// Check if current process is the gateway (allowed to make network connections)
fn is_current_process_gateway() -> bool {
    use std::env;

    // Check environment variable first
    if env::var("ITHERIS_GATEWAY_ALLOW_NETWORK").map(|v| v == "true").unwrap_or(false) {
        return true;
    }

    // Check command line arguments for gateway indicators
    if let Ok(cmd) = env::current_exe() {
        let cmd_str = cmd.to_string_lossy().to_lowercase();
        if cmd_str.contains("gateway") || cmd_str.contains("itheris_gateway") {
            return true;
        }
    }

    // Check argv[0] via /proc/self/cmdline if available (Linux)
    if let Ok(cmdline) = std::fs::read_to_string("/proc/self/cmdline") {
        let cmdline_lower = cmdline.to_lowercase();
        if cmdline_lower.contains("gateway") || cmdline_lower.contains("itheris_gateway") {
            return true;
        }
    }

    false
}

/// Check if a process with given PID is the gateway by examining its cmdline
pub fn is_gateway_process(pid: u32) -> bool {
    let cmdline_path = format!("/proc/{}/cmdline", pid);
    if let Ok(cmdline) = std::fs::read_to_string(&cmdline_path) {
        let cmdline_lower = cmdline.to_lowercase();
        if cmdline_lower.contains("gateway") || cmdline_lower.contains("itheris_gateway") {
            return true;
        }
    }
    false
}

/// Verify no external network connections exist
pub fn verify_network_isolation() -> bool {
    let output = Command::new("ss")
        .args(&["-t", "-n"])
        .output();

    if let Ok(output) = output {
        let connections = String::from_utf8_lossy(&output.stdout);
        
        // Check for non-localhost connections
        for line in connections.lines() {
            if line.contains("ESTAB") && !line.contains("127.0.0.1") && !line.contains("::1") {
                log::warn!("External connection detected: {}", line);
                return false;
            }
        }
    }

    true
}

/// Check memory pressure and prevent OOM
pub fn check_memory_pressure() -> Result<bool, String> {
    let meminfo = std::fs::read_to_string("/proc/meminfo")
        .map_err(|e| format!("Failed to read meminfo: {}", e))?;

    let mut total = 0u64;
    let mut available = 0u64;
    let mut swap_total = 0u64;
    let mut swap_used = 0u64;

    for line in meminfo.lines() {
        if line.starts_with("MemTotal:") {
            total = line.split_whitespace().nth(1).unwrap_or("0").parse().unwrap_or(0);
        } else if line.starts_with("MemAvailable:") {
            available = line.split_whitespace().nth(1).unwrap_or("0").parse().unwrap_or(0);
        } else if line.starts_with("SwapTotal:") {
            swap_total = line.split_whitespace().nth(1).unwrap_or("0").parse().unwrap_or(0);
        } else if line.starts_with("SwapFree:") {
            let swap_free: u64 = line.split_whitespace().nth(1).unwrap_or("0").parse().unwrap_or(0);
            swap_used = swap_total.saturating_sub(swap_free);
        }
    }

    let memory_percent = ((total - available) as f64 / total as f64) * 100.0;
    let swap_percent = (swap_used as f64 / swap_total as f64) * 100.0;

    log::info!("Memory: {:.1}% used, Swap: {:.1}% used", memory_percent, swap_percent);

    // Alert if approaching dangerous levels
    if memory_percent > 85.0 || swap_percent > 80.0 {
        log::warn!("High memory pressure detected - risk of OOM kill");
        return Ok(false);
    }

    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_local_policy_default() {
        let config = LocalPolicyConfig::default();
        assert!(config.enabled);
        assert_eq!(config.memory_limit_mb, 2048);
        assert_eq!(config.cpu_limit_percent, 50.0);
        assert!(config.allow_gateway_network);
    }

    #[test]
    fn test_is_gateway_process_with_env_var() {
        // Test that ITHERIS_GATEWAY_ALLOW_NETWORK=true is detected
        std::env::set_var("ITHERIS_GATEWAY_ALLOW_NETWORK", "true");
        assert!(is_current_process_gateway());
        std::env::remove_var("ITHERIS_GATEWAY_ALLOW_NETWORK");
    }

    #[test]
    fn test_is_gateway_process_without_env_var() {
        // Without the env var, should return false for normal processes
        std::env::remove_var("ITHERIS_GATEWAY_ALLOW_NETWORK");
        assert!(!is_current_process_gateway());
    }

    #[test]
    fn test_is_gateway_process_with_invalid_pid() {
        // Invalid PID should return false
        assert!(!is_gateway_process(999999));
        assert!(!is_gateway_process(1));
    }

    #[test]
    fn test_is_gateway_process_cmdline() {
        // Test is_gateway_process checks cmdline for "gateway" or "itheris_gateway"
        // This tests the helper function signature and logic
        // Note: These will return false on systems without such processes
        assert!(!is_gateway_process(999999));
    }
}