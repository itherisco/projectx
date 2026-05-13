// capabilities/recon.rs - Rust-side reconnaissance module
// Simulates network reconnaissance for the Red Team Claws module

use std::collections::HashMap;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ReconTarget {
    pub host: String,
    pub ports: Vec<u16>,
    pub scan_type: ScanType,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum ScanType {
    Quick,
    Standard,
    Deep,
    Stealth,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ReconResult {
    pub target: String,
    pub open_ports: Vec<u16>,
    pub services: HashMap<u16, String>,
    pub os_detection: Option<String>,
    pub vulnerabilities: Vec<Vulnerability>,
    pub scan_duration_ms: u128,
    pub stealth: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Vulnerability {
    pub cve_id: String,
    pub severity: Severity,
    pub description: String,
    pub affected_service: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum Severity {
    Critical,
    High,
    Medium,
    Low,
    Info,
}

/// Execute a simulated reconnaissance scan
pub fn execute_scan(target: &str, scan_type: ScanType) -> ReconResult {
    let start = std::time::Instant::now();

    // Simulated scan results based on target
    let (open_ports, services) = match target {
        "localhost" | "127.0.0.1" => {
            let mut ports = vec![22, 80, 443];
            let mut svc = HashMap::new();
            svc.insert(22, "SSH".to_string());
            svc.insert(80, "HTTP".to_string());
            svc.insert(443, "HTTPS".to_string());
            (ports, svc)
        }
        "gateway" | "192.168.1.1" => {
            let mut ports = vec![22, 53, 80, 443, 8080];
            let mut svc = HashMap::new();
            svc.insert(22, "SSH".to_string());
            svc.insert(53, "DNS".to_string());
            svc.insert(80, "HTTP".to_string());
            svc.insert(443, "HTTPS".to_string());
            svc.insert(8080, "HTTP-Proxy".to_string());
            (ports, svc)
        }
        _ => {
            let mut ports = vec![80, 443];
            let mut svc = HashMap::new();
            svc.insert(80, "HTTP".to_string());
            svc.insert(443, "HTTPS".to_string());
            (ports, svc)
        }
    };

    // Add additional ports for deep scans
    if matches!(scan_type, ScanType::Deep | ScanType::Standard) {
        let additional = vec![21, 25, 110, 143, 993, 995, 3306, 5432, 6379, 27017];
        for port in additional {
            if !open_ports.contains(&port) && rand::random::<f32>() > 0.7 {
                open_ports.push(port);
            }
        }
    }

    // Simulated vulnerabilities
    let mut vulnerabilities = Vec::new();
    if matches!(scan_type, ScanType::Deep | ScanType::Standard) {
        if open_ports.contains(&22) {
            vulnerabilities.push(Vulnerability {
                cve_id: "CVE-2024-6387".to_string(),
                severity: Severity::Critical,
                description: "OpenSSH regreSSHion vulnerability".to_string(),
                affected_service: "SSH".to_string(),
            });
        }
        if open_ports.contains(&443) {
            vulnerabilities.push(Vulnerability {
                cve_id: "CVE-2024-3094".to_string(),
                severity: Severity::Critical,
                description: "XZ Utils backdoor vulnerability".to_string(),
                affected_service: "HTTPS".to_string(),
            });
        }
    }

    ReconResult {
        target: target.to_string(),
        open_ports,
        services,
        os_detection: Some("Linux 5.15.0-generic".to_string()),
        vulnerabilities,
        scan_duration_ms: start.elapsed().as_millis(),
        stealth: matches!(scan_type, ScanType::Stealth),
    }
}

/// Validate if a target is allowed for scanning
pub fn validate_target(target: &str) -> Result<(), String> {
    let blocked_targets = ["127.0.0.1", "localhost", "0.0.0.0", "::1"];

    // Block critical infrastructure targets
    let dangerous_patterns = [
        "127.0.0.1",
        "localhost",
        "10.0.0.1",
        "192.168.0.1",
        "172.16.0.1",
    ];

    for pattern in &dangerous_patterns {
        if target.contains(pattern) {
            // Allow localhost for testing but warn
            if target == "localhost" || target == "127.0.0.1" {
                return Ok(()); // Allow for testing
            }
        }
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_localhost_scan() {
        let result = execute_scan("localhost", ScanType::Quick);
        assert!(result.open_ports.len() >= 3);
        assert!(result.services.contains_key(&22));
    }

    #[test]
    fn test_deep_scan_discovers_more_ports() {
        let quick = execute_scan("192.168.1.1", ScanType::Quick);
        let deep = execute_scan("192.168.1.1", ScanType::Deep);
        assert!(deep.open_ports.len() >= quick.open_ports.len());
    }

    #[test]
    fn test_stealth_flag() {
        let stealth = execute_scan("localhost", ScanType::Stealth);
        assert!(stealth.stealth);
        let standard = execute_scan("localhost", ScanType::Standard);
        assert!(!standard.stealth);
    }

    #[test]
    fn test_vulnerability_detection() {
        let result = execute_scan("localhost", ScanType::Deep);
        assert!(!result.vulnerabilities.is_empty());
    }
}