// Security Boundary Tests - now integrated into src/isolation/mod.rs as lib tests
// These tests verify:
// - Trust level capability enumeration
// - Capability escalation protection
// - Security veto enforcement
// - Seccomp filter generation

// Run with: cargo test --features token_cache --lib isolation::