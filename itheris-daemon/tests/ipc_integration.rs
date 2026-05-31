// IPC Integration Tests - now integrated into src/token_cache.rs as lib tests
// These tests verify:
// - Token validation and replay protection (Priority 2)
// - JSON parsing resilience
// - Persistent storage across daemon restarts

// Run with: cargo test --features token_cache --lib token_cache::