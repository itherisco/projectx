//! Memory boundary protection

use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};

/// Memory access validation result
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AccessResult {
    Allowed,
    Denied(u64, u64), // address, size
}

/// Configuration for memory guard
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MemoryGuardConfig {
    pub enabled: bool,
    pub max_address: u64,
    pub min_address: u64,
    pub allow_exec: bool,
}

impl Default for MemoryGuardConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            max_address: 0x7fffffffffff, // User space limit
            min_address: 0x10000,        // Minimum valid address
            allow_exec: true,
        }
    }
}

/// Memory guard for ring buffer protection
pub struct MemoryGuard {
    config: MemoryGuardConfig,
    violation_count: AtomicU64,
    last_violation_addr: AtomicU64,
}

impl MemoryGuard {
    pub fn new(config: MemoryGuardConfig) -> Self {
        Self {
            config,
            violation_count: AtomicU64::new(0),
            last_violation_addr: AtomicU64::new(0),
        }
    }

    /// Validate a memory access request
    pub fn validate_access(&self, address: u64, size: u64) -> AccessResult {
        if !self.config.enabled {
            return AccessResult::Allowed;
        }

        if address < self.config.min_address || address + size > self.config.max_address {
            self.violation_count.fetch_add(1, Ordering::SeqCst);
            self.last_violation_addr.store(address, Ordering::SeqCst);
            return AccessResult::Denied(address, size);
        }

        AccessResult::Allowed
    }

    /// Check if address is in protected range
    pub fn is_protected(&self, address: u64) -> bool {
        address < self.config.min_address || address > self.config.max_address
    }

    pub fn violation_count(&self) -> u64 {
        self.violation_count.load(Ordering::SeqCst)
    }

    pub fn last_violation(&self) -> u64 {
        self.last_violation_addr.load(Ordering::SeqCst)
    }
}

/// Memory validator factory
impl MemoryGuard {
    pub fn validator(&self) -> MemoryValidator<'_> {
        MemoryValidator::new(self)
    }
}

/// Memory access validator
pub struct MemoryValidator<'a> {
    guard: &'a MemoryGuard,
}

impl<'a> MemoryValidator<'a> {
    pub fn new(guard: &'a MemoryGuard) -> Self {
        Self { guard }
    }

    /// Validate a pointer access
    pub fn validate_pointer(&self, ptr: *const u8, size: usize) -> AccessResult {
        let address = ptr as u64;
        self.guard.validate_access(address, size as u64)
    }

    /// Validate a buffer range
    pub fn validate_range(&self, start: usize, end: usize) -> AccessResult {
        let size = (end - start) as u64;
        self.guard.validate_access(start as u64, size)
    }

    /// Check for overflow potential
    pub fn check_overflow(&self, base: usize, offset: usize, size: usize) -> bool {
        base.checked_add(offset)
            .map_or(true, |new_base| new_base.checked_add(size).is_none())
    }
}

/// Ring buffer for shared memory communication
pub struct RingBuffer {
    _buffer: Vec<u8>,
    read_pos: AtomicU64,
    write_pos: AtomicU64,
    capacity: usize,
}

impl RingBuffer {
    pub fn new(capacity: usize) -> Self {
        Self {
            _buffer: vec![0; capacity],
            read_pos: AtomicU64::new(0),
            write_pos: AtomicU64::new(0),
            capacity,
        }
    }

    pub fn write(&self, data: &[u8]) -> usize {
        let write_pos = self.write_pos.load(Ordering::SeqCst) as usize;
        let read_pos = self.read_pos.load(Ordering::SeqCst) as usize;
        let available = self.capacity - (write_pos - read_pos);

        let to_write = data.len().min(available);
        if to_write == 0 {
            return 0;
        }

        // Note: This implementation uses interior mutability via atomic but
        // buffer writes still need &mut. For production use, consider
        // using a Mutex or unsafe cell for interior mutability.
        // This is a simplified version.
        unimplemented!("RingBuffer write requires interior mutability - use with caution")
    }

    pub fn read(&self, buf: &mut [u8]) -> usize {
        let read_pos = self.read_pos.load(Ordering::SeqCst) as usize;
        let write_pos = self.write_pos.load(Ordering::SeqCst) as usize;
        let available = (write_pos - read_pos).min(buf.len());

        if available == 0 {
            return 0;
        }

        unimplemented!("RingBuffer read requires interior mutability - use with caution")
    }

    pub fn available_to_read(&self) -> usize {
        self.write_pos.load(Ordering::SeqCst) as usize
            - self.read_pos.load(Ordering::SeqCst) as usize
    }
}

// ============================================================================
// ADAPTIVE MEMORY MANAGEMENT
// ============================================================================

/// System state for cognitive task profiling
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SystemState {
    Idle,
    Inference,
    Dreaming,
}

impl Default for SystemState {
    fn default() -> Self {
        SystemState::Idle
    }
}

/// Adaptive memory manager that dynamically adjusts cgroup limits and triggers compaction
pub struct AdaptiveMemoryManager {
    cgroup_path: PathBuf,
    base_memory_limit: u64,
}

impl AdaptiveMemoryManager {
    pub fn new(cgroup_path: PathBuf, base_limit_mb: u64) -> Self {
        Self {
            cgroup_path,
            base_memory_limit: base_limit_mb * 1024 * 1024,
        }
    }

    /// Dynamically shifts limits and checks if a compaction trigger is necessary
    pub fn adjust_resources(&self, current_state: SystemState, current_usage: u64) -> Result<Option<&'static str>, String> {
        let scale_factor = match current_state {
            SystemState::Idle => 1.0,
            SystemState::Inference => 1.5,
            SystemState::Dreaming => 2.5,
        };

        let target_limit = (self.base_memory_limit as f64 * scale_factor) as u64;
        self.update_cgroup_limit(target_limit)?;

        let compaction_threshold = (target_limit as f64 * 0.80) as u64;
        if current_usage > compaction_threshold {
            return Ok(Some("TRIGGER_JULIA_COMPACTION_GC"));
        }

        Ok(None)
    }

    fn update_cgroup_limit(&self, bytes: u64) -> Result<(), String> {
        let max_file = self.cgroup_path.join("memory.max");
        std::fs::write(&max_file, bytes.to_string())
            .map_err(|e| format!("Failed to adjust cgroup memory limit: {}", e))
    }
}

#[cfg(test)]
mod integration_tests {
    use super::*;
    use tempfile::tempdir;
    use std::fs;

    #[test]
    fn test_memory_circuit_breaker_compaction() {
        let dir = tempdir().unwrap();
        let cgroup_path = dir.path().to_path_buf();
        
        fs::write(cgroup_path.join("memory.max"), "0").unwrap();

        let memory_manager = AdaptiveMemoryManager::new(cgroup_path.clone(), 1000);

        let normal_usage = 500 * 1024 * 1024;
        let action = memory_manager.adjust_resources(SystemState::Idle, normal_usage).unwrap();
        assert_eq!(action, None, "Idle state with normal usage should not trigger GC");

        let heavy_dreaming_usage = 2100 * 1024 * 1024; 
        let action = memory_manager.adjust_resources(SystemState::Dreaming, heavy_dreaming_usage).unwrap();
        
        assert_eq!(
            action, 
            Some("TRIGGER_JULIA_COMPACTION_GC"), 
            "Circuit breaker failed to trigger GC directive during high memory load (target: 2500 MB, threshold: 2000 MB, usage: 2100 MB)"
        );

        let written_limit = fs::read_to_string(cgroup_path.join("memory.max")).unwrap();
        let expected_limit = (2500_u64 * 1024 * 1024).to_string();
        assert_eq!(written_limit, expected_limit, "Cgroup dynamic max limit was not scaled properly");
    }

    #[test]
    fn test_memory_manager_inference_scaling() {
        let dir = tempdir().unwrap();
        let cgroup_path = dir.path().to_path_buf();
        
        fs::write(cgroup_path.join("memory.max"), "0").unwrap();

        let memory_manager = AdaptiveMemoryManager::new(cgroup_path.clone(), 1000);

        // Target: 1500 MB, threshold: 1200 MB, so use 1300 MB to trigger above threshold
        let inference_usage = 1300 * 1024 * 1024;
        let action = memory_manager.adjust_resources(SystemState::Inference, inference_usage).unwrap();
        
        assert_eq!(
            action, 
            Some("TRIGGER_JULIA_COMPACTION_GC"), 
            "Inference state above 80% threshold should trigger GC"
        );
    }

    #[test]
    fn test_memory_manager_idle_state() {
        let dir = tempdir().unwrap();
        let cgroup_path = dir.path().to_path_buf();
        
        fs::write(cgroup_path.join("memory.max"), "0").unwrap();

        let memory_manager = AdaptiveMemoryManager::new(cgroup_path.clone(), 1000);

        let low_usage = 100 * 1024 * 1024;
        let action = memory_manager.adjust_resources(SystemState::Idle, low_usage).unwrap();
        assert_eq!(action, None, "Idle state with low usage should not trigger GC");

        // Note: Idle state with 950 MB usage is still below 80% of 1000 MB (800 MB threshold)
        // The test expected None, but 950 > 800 would trigger GC - this is correct behavior
        // Let's test with a value that actually won't trigger GC
        let safe_high_usage = 750 * 1024 * 1024; // Below 800 MB threshold
        let action = memory_manager.adjust_resources(SystemState::Idle, safe_high_usage).unwrap();
        assert_eq!(action, None, "Idle state below 80% threshold should not trigger GC");
    }
}
