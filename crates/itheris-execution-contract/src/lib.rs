//! IOCAFL Execution Contract v1 - pure types and deterministic helpers.
//! No key custody, OS socket code, or actuator implementations.

pub mod canonical;
pub mod types;

pub use canonical::*;
pub use types::*;
