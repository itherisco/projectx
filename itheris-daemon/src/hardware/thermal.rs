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
