//! # Lego Device Discovery Module
//!
//! Implements dynamic discovery and loading of Lego device definitions from the
//! /home/user/projectx/legos directory. Enables dynamic capability registration
//! for discovered devices (Gap C1, C4).
//!
//! ## Gap C1 (CRITICAL): Legos directory not loaded by system
//! This module provides the discovery mechanism to find and load Lego device
//! definitions at runtime.
//!
//! ## Gap C4 (MEDIUM): Static capability registry
//! This module enables dynamic capability registration for discovered devices
//! rather than a static pre-configured registry.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::path::Path;
use std::sync::Arc;
use tokio::sync::RwLock;
use walkdir::WalkDir;

use crate::kernel::{ActionType, Capability, ItherisDaemonKernel};
use chrono::Utc;

/// Lego device definition parsed from JSON files
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LegoDefinition {
    /// Unique name/identifier for the Lego device
    pub name: String,
    /// Optional command template for executable devices
    #[serde(default)]
    pub command_template: Option<String>,
    /// Category (e.g., "cyber", "agrotech")
    #[serde(default)]
    pub category: Option<String>,
    /// Priority level (1 = highest)
    #[serde(default)]
    pub priority: Option<u32>,
    /// Human-readable description
    #[serde(default)]
    pub description: Option<String>,
}

/// A fully discovered and initialized Lego device
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LegoDevice {
    /// Unique brick identifier
    pub brick_id: String,
    /// Device type (from category or name)
    pub device_type: String,
    /// Capabilities granted to this device
    pub capabilities: Vec<DeviceCapability>,
    /// Available sensor ports
    pub sensor_ports: Vec<u16>,
    /// Available actuator ports
    pub actuator_ports: Vec<u16>,
    /// Command template if executable
    pub command_template: Option<String>,
    /// Priority level
    pub priority: u32,
    /// Description
    pub description: String,
}

/// A capability exposed by a Lego device
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceCapability {
    /// Unique capability identifier
    pub identity: String,
    /// Action types this capability allows
    pub actions: Vec<ActionType>,
    /// Whether this is a sensor capability
    pub is_sensor: bool,
    /// Whether this is an actuator capability
    pub is_actuator: bool,
}

/// The Lego device discovery service
pub struct LegoDiscoveryService {
    /// Path to the legos directory
    legos_dir: Path,
    /// Discovered devices cache
    devices: Arc<RwLock<HashMap<String, LegoDevice>>>,
    /// Reference to kernel for capability registration
    kernel: Option<Arc<RwLock<ItherisDaemonKernel>>>,
}

impl LegoDiscoveryService {
    /// Create a new Lego discovery service
    pub fn new(legos_dir: Path) -> Self {
        Self {
            legos_dir,
            devices: Arc::new(RwLock::new(HashMap::new())),
            kernel: None,
        }
    }

    /// Create with kernel reference for capability registration
    pub fn with_kernel(legos_dir: Path, kernel: Arc<RwLock<ItherisDaemonKernel>>) -> Self {
        Self {
            legos_dir,
            devices: Arc::new(RwLock::new(HashMap::new())),
            kernel: Some(kernel),
        }
    }

    /// Discover all Lego devices in the legos directory
    pub async fn discover_legos(&self) -> Result<Vec<LegoDevice>, LegoDiscoveryError> {
        log::info!("🔍 Discovering Lego devices in {:?}", self.legos_dir);

        let mut discovered_devices = Vec::new();

        // Walk the legos directory
        for entry in WalkDir::new(&self.legos_dir)
            .max_depth(2)
            .into_iter()
            .filter_map(|e| e.ok())
        {
            let path = entry.path();

            // Only process JSON files
            if path.extension().and_then(|s| s.to_str()) != Some("json") {
                continue;
            }

            log::debug!("📄 Found JSON file: {:?}", path);

            match self.parse_lego_definition(path) {
                Ok(device) => {
                    log::info!(
                        "✅ Discovered Lego device: {} ({})",
                        device.brick_id,
                        device.device_type
                    );
                    discovered_devices.push(device);
                }
                Err(e) => {
                    log::warn!("⚠️  Failed to parse {:?}: {}", path, e);
                }
            }
        }

        // Update cache
        let mut cache = self.devices.write().await;
        cache.clear();
        for device in &discovered_devices {
            cache.insert(device.brick_id.clone(), device.clone());
        }

        log::info!(
            "🎯 Discovered {} Lego device(s)",
            discovered_devices.len()
        );

        Ok(discovered_devices)
    }

    /// Parse a single Lego definition JSON file
    fn parse_lego_definition(&self, path: &Path) -> Result<LegoDevice, LegoDiscoveryError> {
        let content = fs::read_to_string(path)
            .map_err(|e| LegoDiscoveryError::IoError(format!("Failed to read {}: {}", path.display(), e)))?;

        let definition: LegoDefinition = serde_json::from_str(&content)
            .map_err(|e| LegoDiscoveryError::ParseError(format!("Failed to parse {}: {}", path.display(), e)))?;

        // Generate brick_id from filename
        let brick_id = path
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("unknown")
            .to_string();

        // Determine device type from category or name
        let device_type = definition
            .category
            .clone()
            .unwrap_or_else(|| definition.name.clone());

        // Generate capabilities based on device properties
        let capabilities = self.generate_capabilities(&definition, &brick_id);

        // Generate sensor and actuator ports based on category
        let (sensor_ports, actuator_ports) = self.generate_ports(&definition);

        Ok(LegoDevice {
            brick_id: brick_id.clone(),
            device_type,
            capabilities,
            sensor_ports,
            actuator_ports,
            command_template: definition.command_template,
            priority: definition.priority.unwrap_or(1),
            description: definition.description.unwrap_or_default(),
        })
    }

    /// Generate capabilities for a Lego device based on its definition
    fn generate_capabilities(
        &self,
        definition: &LegoDefinition,
        brick_id: &str,
    ) -> Vec<DeviceCapability> {
        let mut capabilities = Vec::new();

        // Base capability: device identity
        capabilities.push(DeviceCapability {
            identity: format!("lego:{}:identity", brick_id),
            actions: vec![],
            is_sensor: false,
            is_actuator: false,
        });

        // Category-based capabilities
        match definition.category.as_deref() {
            Some("cyber") => {
                // Network scanning capability
                capabilities.push(DeviceCapability {
                    identity: format!("lego:{}:network_scan", brick_id),
                    actions: vec![ActionType::Execute, ActionType::NetworkRequest],
                    is_sensor: true,
                    is_actuator: false,
                });
            }
            Some("agrotech") => {
                // Sensor reading capability
                capabilities.push(DeviceCapability {
                    identity: format!("lego:{}:sensor_read", brick_id),
                    actions: vec![ActionType::ReadFile],
                    is_sensor: true,
                    is_actuator: false,
                });
            }
            _ => {
                // Generic capability
                capabilities.push(DeviceCapability {
                    identity: format!("lego:{}:generic", brick_id),
                    actions: vec![ActionType::Execute],
                    is_sensor: false,
                    is_actuator: false,
                });
            }
        }

        // If has command template, add execute capability
        if definition.command_template.is_some() {
            capabilities.push(DeviceCapability {
                identity: format!("lego:{}:execute", brick_id),
                actions: vec![ActionType::Execute],
                is_sensor: false,
                is_actuator: true,
            });
        }

        capabilities
    }

    /// Generate sensor and actuator ports based on device category
    fn generate_ports(&self, definition: &LegoDefinition) -> (Vec<u16>, Vec<u16>) {
        let sensor_ports: Vec<u16>;
        let actuator_ports: Vec<u16>;

        match definition.category.as_deref() {
            Some("cyber") => {
                // Network tools use high ports
                sensor_ports = vec![8000, 8080, 8443];
                actuator_ports = vec![22, 23, 80, 443];
            }
            Some("agrotech") => {
                // Agricultural sensors use GPIO-style ports
                sensor_ports = vec![4, 17, 27];  // Common GPIO pins for sensors
                actuator_ports = vec![18, 21, 22]; // Common GPIO pins for actuators
            }
            _ => {
                // Default ports
                sensor_ports = vec![1, 2, 3];
                actuator_ports = vec![10, 11, 12];
            }
        }

        (sensor_ports, actuator_ports)
    }

    /// Get all discovered devices
    pub async fn get_devices(&self) -> HashMap<String, LegoDevice> {
        self.devices.read().await.clone()
    }

    /// Get a specific device by brick_id
    pub async fn get_device(&self, brick_id: &str) -> Option<LegoDevice> {
        self.devices.read().await.get(brick_id).cloned()
    }

    /// Register capabilities for discovered devices with the kernel
    pub async fn register_capabilities_with_kernel(
        &self,
    ) -> Result<(), LegoDiscoveryError> {
        let kernel = self.kernel.as_ref()
            .ok_or(LegoDiscoveryError::KernelNotAvailable)?;

        let devices = self.devices.read().await;

        for (brick_id, device) in devices.iter() {
            for capability in &device.capabilities {
                // Convert DeviceCapability to kernel Capability
                let kernel_capability = Capability {
                    identity: capability.identity.clone(),
                    actions: capability.actions.clone(),
                    expires_at: Utc::now() + chrono::Duration::hours(24), // 24 hour expiry
                    max_uses: None,
                    used_count: 0,
                };

                // Register with kernel
                let mut kernel_guard = kernel.write().await;
                kernel_guard.capabilities.write().await.insert(
                    capability.identity.clone(),
                    kernel_capability,
                );

                log::info!(
                    "📝 Registered capability: {} for device: {}",
                    capability.identity,
                    brick_id
                );
            }
        }

        log::info!("✅ Dynamic capability registration complete");
        Ok(())
    }

    /// Discover and register in one operation
    pub async fn discover_and_register(&self) -> Result<Vec<LegoDevice>, LegoDiscoveryError> {
        let devices = self.discover_legos().await?;

        if self.kernel.is_some() {
            self.register_capabilities_with_kernel().await?;
        }

        Ok(devices)
    }
}

/// Errors that can occur during Lego discovery
#[derive(Debug)]
pub enum LegoDiscoveryError {
    #[error("IO error: {0}")]
    IoError(String),

    #[error("Parse error: {0}")]
    ParseError(String),

    #[error("Kernel not available for capability registration")]
    KernelNotAvailable,

    #[error("Discovery error: {0}")]
    DiscoveryError(String),
}

impl std::fmt::Display for LegoDiscoveryError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            LegoDiscoveryError::IoError(msg) => write!(f, "IO error: {}", msg),
            LegoDiscoveryError::ParseError(msg) => write!(f, "Parse error: {}", msg),
            LegoDiscoveryError::KernelNotAvailable => write!(f, "Kernel not available"),
            LegoDiscoveryError::DiscoveryError(msg) => write!(f, "Discovery error: {}", msg),
        }
    }
}

impl std::error::Error for LegoDiscoveryError {}

/// Create a default Lego discovery service pointing to /home/user/projectx/legos
pub fn create_lego_discovery_service() -> LegoDiscoveryService {
    LegoDiscoveryService::new(Path::new("/home/user/projectx/legos").to_path_buf())
}

/// Create a Lego discovery service with kernel integration
pub fn create_lego_discovery_with_kernel(
    kernel: Arc<RwLock<ItherisDaemonKernel>>,
) -> LegoDiscoveryService {
    LegoDiscoveryService::with_kernel(
        Path::new("/home/user/projectx/legos").to_path_buf(),
        kernel,
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs::TempDir;
    use std::io::Write;

    #[test]
    fn test_parse_lego_definition() {
        // Create temp directory with test JSON
        let temp_dir = TempDir::new().unwrap();
        let test_file = temp_dir.path().join("test_device.json");
        
        let json_content = r#"{
            "name": "test_device",
            "command_template": "test -c {}",
            "category": "cyber",
            "priority": 1,
            "description": "Test device"
        }"#;
        
        let mut file = std::fs::File::create(&test_file).unwrap();
        file.write_all(json_content.as_bytes()).unwrap();

        let service = LegoDiscoveryService::new(temp_dir.path().to_path_buf());
        let device = service.parse_lego_definition(&test_file).unwrap();

        assert_eq!(device.brick_id, "test_device");
        assert_eq!(device.device_type, "cyber");
        assert!(device.command_template.is_some());
        assert!(!device.capabilities.is_empty());
    }

    #[test]
    fn test_generate_capabilities() {
        let service = LegoDiscoveryService::new(Path::new("/tmp").to_path_buf());
        
        let definition = LegoDefinition {
            name: "test".to_string(),
            command_template: Some("test -c {}".to_string()),
            category: Some("cyber".to_string()),
            priority: Some(1),
            description: Some("Test".to_string()),
        };
        
        let capabilities = service.generate_capabilities(&definition, "test_brick");
        
        assert!(!capabilities.is_empty());
        assert!(capabilities.iter().any(|c| c.identity.contains("network_scan")));
    }
}
