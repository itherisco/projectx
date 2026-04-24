use std::fs;

pub struct MemoryMonitor;

impl MemoryMonitor {
    pub static mut SIMULATION_MEMORY_KB: Option<u64> = None;

    pub fn get_free_memory_kb() -> Option<u64> {
        unsafe {
            if let Some(sim_mem) = Self::SIMULATION_MEMORY_KB {
                return Some(sim_mem);
            }
        }
        if let Ok(content) = fs::read_to_string("/proc/meminfo") {
            for line in content.lines() {
                if line.starts_with("MemAvailable:") {
                    let parts: Vec<&str> = line.split_whitespace().collect();
                    if parts.len() >= 2 {
                        return parts[1].parse::<u64>().ok();
                    }
                }
            }
        }
        None
    }
}
