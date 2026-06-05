//! # Security Module - Hardware Root of Trust
//!
//! Provides hardware-anchored security primitives including:
//! - TPM 2.0 HardwareWarden for key sealing/unsealing
//! - SecretKey wrapper with zeroize on drop
//! - PCR-based attestation policy enforcement
//! - IP whitelist evaluation for network policy enforcement

pub mod tpm;
pub mod whitelist;

pub use tpm::{HardwareWarden, SecretKey, TpmSealError};
pub use whitelist::is_safe_lan_ip;
