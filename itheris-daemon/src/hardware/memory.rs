use std::fs;
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

pub static mut SIMULATION_MEMORY_KB: Option<u64> = None;

// Hardware-aware memory monitoring state
lazy_static::lazy_static! {
    static ref MEMORY_STATE: Mutex<MemoryState> = Mutex::new(MemoryState::new());
}

#[derive(Debug)]
struct MemoryState {
    last_gc_trigger: u64,     // Unix timestamp of last GC trigger
    system_startup_time: u64, // System startup time
    swap_threshold: f32,      // Swap threshold (zram-aware via env)
}

impl MemoryState {
    fn new() -> Self {
        // Note: system_startup_time should be reset via reset_startup_time() at daemon init
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();

        // Get threshold from environment variable with zram-friendly default
        let swap_threshold = std::env::var("ITHERIS_SWAP_THRESHOLD")
            .unwrap_or_else(|_| "80.0".to_string())
            .parse::<f32>()
            .unwrap_or(80.0);

        Self {
            last_gc_trigger: 0,
            system_startup_time: now,
            swap_threshold,
        }
    }

    /// Reset startup time - call this at daemon initialization
    pub fn reset_startup_time(&mut self) {
        self.system_startup_time = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();
    }

    fn get_swap_threshold(&self) -> f32 {
        self.swap_threshold
    }

    fn can_trigger_gc(&self) -> bool {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();

        // Cooldown: Must wait 120 seconds between GC triggers
        let time_since_last_gc = now.saturating_sub(self.last_gc_trigger);
        if time_since_last_gc < 120 {
            return false;
        }

        // Startup buffer: Ignore memory spikes during first 60 seconds
        let time_since_startup = now.saturating_sub(self.system_startup_time);
        if time_since_startup < 60 {
            return false;
        }

        true
    }

    fn record_gc_trigger(&mut self) {
        self.last_gc_trigger = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();
    }
}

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

    pub fn check_memory_pressure() -> bool {
        let mut state = MEMORY_STATE.lock().unwrap();

        // Check cooldown timer and startup buffer
        if !state.can_trigger_gc() {
            return false;
        }

        // Primary check: Available RAM (always applies)
        if let Some(available_kb) = Self::get_free_memory_kb() {
            let available_mb = available_kb / 1024;

            // Critical RAM threshold
            if available_mb < 500 {
                state.record_gc_trigger();
                return true;
            }
        }

        // Secondary check: Swap usage (zram-aware)
        if let Ok(content) = fs::read_to_string("/proc/meminfo") {
            let mut swap_total = 0u64;
            let mut swap_free = 0u64;

            for line in content.lines() {
                if line.starts_with("SwapTotal:") {
                    swap_total = line
                        .split_whitespace()
                        .nth(1)
                        .and_then(|s| s.parse().ok())
                        .unwrap_or(0);
                } else if line.starts_with("SwapFree:") {
                    swap_free = line
                        .split_whitespace()
                        .nth(1)
                        .and_then(|s| s.parse().ok())
                        .unwrap_or(0);
                }
            }

            if swap_total > 0 {
                let swap_used = swap_total - swap_free;
                let swap_usage_percent = (swap_used as f32 / swap_total as f32) * 100.0;
                let threshold = state.get_swap_threshold();

                if swap_usage_percent > threshold {
                    state.record_gc_trigger();
                    return true;
                }
            }
        }

        false
    }

    /// Reset the startup time - call this at actual daemon initialization
    /// This ensures the 60s startup buffer works correctly
    pub fn reset_startup_time() {
        let mut state = MEMORY_STATE.lock().unwrap();
        state.reset_startup_time();
    }

    #[deprecated(
        since = "1.0.0",
        note = "Use check_memory_pressure() instead for zram compatibility"
    )]
    pub fn check_swap_pressure() -> bool {
        // Legacy function for backward compatibility
        // Since zram acts like RAM, we now check available RAM instead of swap
        Self::check_memory_pressure()
    }
}
