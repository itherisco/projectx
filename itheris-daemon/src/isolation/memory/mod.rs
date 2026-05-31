//! Memory module - Memory boundary protection

mod guards;

pub use guards::{AccessResult, AdaptiveMemoryManager, MemoryGuard, MemoryGuardConfig, MemoryValidator, RingBuffer, SystemState};
