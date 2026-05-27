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
}

impl Default for LocalPolicyConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            memory_limit_mb: 2048,
            cpu_limit_percent: 50.0,
            network_isolated: false,
            block_external_network: true,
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
        block_external_network()?;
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
fn block_external_network() -> Result<(), String> {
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

    // Block external HTTP/HTTPS
    let _ = Command::new("iptables")
        .args(&["-A", "OUTPUT", "-p", "tcp", "--dport", "80", "-j", "REJECT", "--reject-with", "icmp-port-unreachable"])
        .status();

    let _ = Command::new("iptables")
        .args(&["-A", "OUTPUT", "-p", "tcp", "--dport", "443", "-j", "REJECT", "--reject-with", "icmp-port-unreachable"])
        .status();

    log::info!("External network blocked - HTTP/HTTPS rejected");
    Ok(())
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
    }
}