use std::fs;

pub static mut SIMULATION_MEMORY_KB: Option<u64> = None;

pub struct MemoryMonitor;

impl MemoryMonitor {
    pub fn get_free_memory_kb() -> Option<u64> {
        unsafe {
            if let Some(sim_mem) = SIMULATION_MEMORY_KB {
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

    pub fn check_swap_pressure() -> bool {
        if let Ok(content) = fs::read_to_string("/proc/meminfo") {
            let mut swap_total = 0u64;
            let mut swap_free = 0u64;
            for line in content.lines() {
                if line.starts_with("SwapTotal:") {
                    swap_total = line.split_whitespace().nth(1).and_then(|s| s.parse().ok()).unwrap_or(0);
                } else if line.starts_with("SwapFree:") {
                    swap_free = line.split_whitespace().nth(1).and_then(|s| s.parse().ok()).unwrap_or(0);
                }
            }
            if swap_total > 0 {
                let swap_used = swap_total - swap_free;
                let swap_usage_percent = (swap_used as f32 / swap_total as f32) * 100.0;
                return swap_usage_percent > 10.0;
            }
        }
        false
    }
}
