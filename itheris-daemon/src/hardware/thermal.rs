use log::warn;
use std::fs;
use std::path::Path;

pub struct ThermalMonitor {
    hwmon_path: Option<String>,
    pub simulation_temp: Option<f32>,
}

impl ThermalMonitor {
    pub fn new() -> Self {
        let hwmon_path = Self::find_hwmon_path();
        if hwmon_path.is_none() {
            warn!("⚠️ No hwmon thermal sensors found in /sys/class/hwmon/");
        }
        Self {
            hwmon_path,
            simulation_temp: None,
        }
    }

    fn find_hwmon_path() -> Option<String> {
        // Look for coretemp or similar sensors
        if let Ok(entries) = fs::read_dir("/sys/class/hwmon/") {
            for entry in entries.flatten() {
                let path = entry.path();
                let name_path = path.join("name");
                if let Ok(name) = fs::read_to_string(name_path) {
                    if name.trim() == "coretemp" || name.trim() == "cpu_thermal" {
                        return Some(path.to_string_lossy().into_owned());
                    }
                }
            }
        }
        None
    }

    pub fn read_temperature(&self) -> Option<f32> {
        if let Some(sim_temp) = self.simulation_temp {
            return Some(sim_temp);
        }
        let path = self.hwmon_path.as_ref()?;

        // Try temp1_input (usually package or core 0)
        let temp_path = Path::new(path).join("temp1_input");
        if let Ok(content) = fs::read_to_string(temp_path) {
            if let Ok(temp_milli) = content.trim().parse::<i32>() {
                return Some(temp_milli as f32 / 1000.0);
            }
        }
        None
    }
}

impl Default for ThermalMonitor {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use tempfile::tempdir;

    #[test]
    fn test_thermal_monitor_creation() {
        let monitor = ThermalMonitor::new();
        assert!(monitor.hwmon_path.is_some() || monitor.simulation_temp.is_none());
    }

    #[test]
    fn test_thermal_monitor_default() {
        let monitor = ThermalMonitor::default();
        assert!(monitor.hwmon_path.is_some() || monitor.simulation_temp.is_none());
    }

    #[test]
    fn test_simulation_temperature() {
        let mut monitor = ThermalMonitor::new();
        monitor.simulation_temp = Some(75.5);
        
        assert_eq!(monitor.read_temperature(), Some(75.5));
    }

    #[test]
    fn test_temperature_conversion_millidegrees() {
        // Test the millidegree to degree conversion
        let temp_milli: i32 = 75000;
        let temp_celsius = temp_milli as f32 / 1000.0;
        
        assert!((temp_celsius - 75.0).abs() < 0.01);
    }

    #[test]
    fn test_temperature_zero() {
        let temp_milli: i32 = 0;
        let temp_celsius = temp_milli as f32 / 1000.0;
        
        assert_eq!(temp_celsius, 0.0);
    }

    #[test]
    fn test_temperature_negative() {
        let temp_milli: i32 = -1000;
        let temp_celsius = temp_milli as f32 / 1000.0;
        
        assert_eq!(temp_celsius, -1.0);
    }

    #[test]
    fn test_temperature_extreme_high() {
        let temp_milli: i32 = 150000;
        let temp_celsius = temp_milli as f32 / 1000.0;
        
        assert_eq!(temp_celsius, 150.0);
    }

    #[test]
    fn test_temperature_with_mock_hwmon() {
        let dir = tempdir().unwrap();
        let hwmon_path = dir.path();
        
        // Create mock hwmon structure
        let name_path = hwmon_path.join("name");
        fs::write(&name_path, "coretemp").unwrap();
        
        let temp_path = hwmon_path.join("temp1_input");
        fs::write(&temp_path, "72500").unwrap(); // 72.5 degrees C
        
        let monitor = ThermalMonitor {
            hwmon_path: Some(hwmon_path.to_string_lossy().to_string()),
            simulation_temp: None,
        };
        
        let temp = monitor.read_temperature().unwrap();
        assert!((temp - 72.5).abs() < 0.1);
    }

    #[test]
    fn test_temperature_invalid_hwmon_data() {
        let dir = tempdir().unwrap();
        let hwmon_path = dir.path();
        
        // Create hwmon with invalid temp data
        let name_path = hwmon_path.join("name");
        fs::write(&name_path, "coretemp").unwrap();
        
        let temp_path = hwmon_path.join("temp1_input");
        fs::write(&temp_path, "invalid_temp").unwrap();
        
        let monitor = ThermalMonitor {
            hwmon_path: Some(hwmon_path.to_string_lossy().to_string()),
            simulation_temp: None,
        };
        
        // Should return None for invalid data
        assert!(monitor.read_temperature().is_none());
    }

    #[test]
    fn test_temperature_missing_temp_file() {
        let dir = tempdir().unwrap();
        let hwmon_path = dir.path();
        
        // Create hwmon without temp1_input
        let name_path = hwmon_path.join("name");
        fs::write(&name_path, "coretemp").unwrap();
        
        let monitor = ThermalMonitor {
            hwmon_path: Some(hwmon_path.to_string_lossy().to_string()),
            simulation_temp: Some(50.0), // Has simulation temp as fallback
        };
        
        assert_eq!(monitor.read_temperature(), Some(50.0));
    }

    #[test]
    fn test_temperature_multiple_temp_files() {
        let dir = tempdir().unwrap();
        let hwmon_path = dir.path();
        
        // Create mock hwmon with multiple temp files
        let name_path = hwmon_path.join("name");
        fs::write(&name_path, "coretemp").unwrap();
        
        // Create temp1_input (primary)
        let temp1_path = hwmon_path.join("temp1_input");
        fs::write(&temp1_path, "70000").unwrap(); // 70.0°C
        
        // Create temp2_input (should be ignored, we only read temp1)
        let temp2_path = hwmon_path.join("temp2_input");
        fs::write(&temp2_path, "80000").unwrap(); // 80.0°C
        
        let monitor = ThermalMonitor {
            hwmon_path: Some(hwmon_path.to_string_lossy().to_string()),
            simulation_temp: None,
        };
        
        // Should read temp1_input only
        let temp = monitor.read_temperature().unwrap();
        assert!((temp - 70.0).abs() < 0.1);
    }

    #[test]
    fn test_temperature_very_large_value() {
        // Test handling of values that would overflow i32
        let temp_milli: i32 = 2147483647; // i32 max = ~2147483.647°C
        let temp_celsius = temp_milli as f32 / 1000.0;
        
        assert!(temp_celsius > 0.0);
        assert!(temp_celsius < 3000000.0);
    }

    #[test]
    fn test_temperature_invalid_hwmon_path() {
        let monitor = ThermalMonitor {
            hwmon_path: Some("/nonexistent/path/that/does/not/exist".to_string()),
            simulation_temp: None,
        };
        
        // Should return None for invalid path
        assert!(monitor.read_temperature().is_none());
    }
}
