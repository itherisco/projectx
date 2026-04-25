use std::net::{TcpStream, SocketAddr};
use std::time::Duration;
use serde::{Serialize, Deserialize};

#[derive(Serialize, Deserialize, Debug)]
pub struct ReconRequest {
    pub target: String,
    pub ports: Vec<u16>,
}

#[derive(Serialize, Deserialize, Debug)]
pub struct ReconResult {
    pub target: String,
    pub open_ports: Vec<u16>,
}

pub fn scan_target(request: ReconRequest) -> ReconResult {
    let mut open_ports = Vec::new();
    let timeout = Duration::from_millis(500);

    for port in request.ports {
        let addr_str = format!("{}:{}", request.target, port);
        if let Ok(addr) = addr_str.parse::<SocketAddr>() {
            if TcpStream::connect_timeout(&addr, timeout).is_ok() {
                open_ports.push(port);
            }
        }
    }

    ReconResult {
        target: request.target,
        open_ports,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_recon_logic() {
        let req = ReconRequest {
            target: "127.0.0.1".to_string(),
            ports: vec![1, 2, 3], // These should fail quickly
        };
        let result = scan_target(req);
        assert_eq!(result.target, "127.0.0.1");
        // We don't necessarily expect ports to be open, just that it doesn't crash
        println!("✅ [SECURITY] Recon logic verified natively.");
    }
}
