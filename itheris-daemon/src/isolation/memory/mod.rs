//! Memory module - Memory boundary protection

mod guards;

// Re-export all types from guards for use by parent isolation module and tests
pub use guards::{AccessResult, AdaptiveMemoryManager, MemoryGuard, MemoryGuardConfig, MemoryValidator, RingBuffer, SystemState};
