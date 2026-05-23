//! Memory module - Memory boundary protection

mod guards;

pub use guards::{AccessResult, MemoryGuard, MemoryGuardConfig, MemoryValidator, RingBuffer};
