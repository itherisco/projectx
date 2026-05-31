// Memory Circuit Tests - now integrated into src/isolation/memory/guards.rs as lib tests
// These tests verify:
// - Circuit breaker triggers for Dreaming state under memory pressure
// - Memory scaling factors (1.0x Idle, 1.5x Inference, 2.5x Dreaming)
// - Cgroup limit updates

// Run with: cargo test --features token_cache --lib isolation::memory::