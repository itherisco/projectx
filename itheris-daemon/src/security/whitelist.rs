//! # IP Whitelist Logic for Safe Local Network Evaluation
//!
//! Evaluates whether an IP address belongs to a safe local network (RFC 1918)
//! or the local loopback (localhost). Used by the network watchdog to detect
//! and kill processes attempting unauthorized external connections.

use std::net::IpAddr;

/// Evaluates whether an IP address belongs to a safe local network (RFC 1918)
/// or the local loopback (localhost).
pub fn is_safe_lan_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ipv4) => {
            let octets = ipv4.octets();
            octets[0] == 127 || octets[0] == 10 ||
            (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31) ||
            (octets[0] == 192 && octets[1] == 168) ||
            (octets[0] == 169 && octets[1] == 254)
        }
        IpAddr::V6(ipv6) => {
            ipv6.is_loopback() || (ipv6.segments()[0] & 0xfe00) == 0xfc00
        }
    }
}

#[cfg(test)]
mod tests {
    use std::net::{Ipv4Addr, Ipv6Addr};

    use super::*;

    #[test]
    fn test_localhost_ipv4() {
        assert!(is_safe_lan_ip(IpAddr::V4(Ipv4Addr::new(127, 0, 0, 1))));
    }

    #[test]
    fn test_rfc1918_range_10() {
        assert!(is_safe_lan_ip(IpAddr::V4(Ipv4Addr::new(10, 0, 0, 1))));
    }

    #[test]
    fn test_rfc1918_range_172() {
        assert!(is_safe_lan_ip(IpAddr::V4(Ipv4Addr::new(172, 16, 0, 1))));
        assert!(is_safe_lan_ip(IpAddr::V4(Ipv4Addr::new(172, 31, 255, 255))));
    }

    #[test]
    fn test_rfc1918_range_192() {
        assert!(is_safe_lan_ip(IpAddr::V4(Ipv4Addr::new(192, 168, 1, 1))));
    }

    #[test]
    fn test_link_local_169() {
        assert!(is_safe_lan_ip(IpAddr::V4(Ipv4Addr::new(169, 254, 0, 1))));
    }

    #[test]
    fn test_loopback_ipv6() {
        assert!(is_safe_lan_ip(IpAddr::V6(Ipv6Addr::new(0, 0, 0, 0, 0, 0, 0, 1))));
    }

    #[test]
    fn test_unique_local_ipv6() {
        assert!(is_safe_lan_ip(IpAddr::V6(Ipv6Addr::new(0xfc00, 0, 0, 0, 0, 0, 0, 1))));
    }

    #[test]
    fn test_public_ip_blocked() {
        assert!(!is_safe_lan_ip(IpAddr::V4(Ipv4Addr::new(8, 8, 8, 8))));
        assert!(!is_safe_lan_ip(IpAddr::V4(Ipv4Addr::new(1, 1, 1, 1))));
    }
}

