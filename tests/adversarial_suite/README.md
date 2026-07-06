# Adversarial Test Suite - Itheris Security Testing

```bash
# Run all adversarial kernel tests
cd itheris-daemon && cargo test --lib adversarial

# Run all kernel tests (includes adversarial)
cd itheris-daemon && cargo test --lib kernel::

# Run IPC/UDS fuzzing (requires daemon running)
python3 tests/adversarial_suite/python/uds_fuzzer.py
```

## Test Modules

| Module | Language | Purpose | Location |
|--------|----------|---------|----------|
| `uds_fuzzer.py` | Python | IPC/UDS fuzzing - malformed JSON payloads | `python/uds_fuzzer.py` |
| `adversarial_tests` | Rust | LEP negativity, identity, missing fields | `src/kernel.rs` (lines 1166-1290) |
| `adversarial_veto_tests.jl` | Julia | Contradictory commands, safety conflicts | `julia/adversarial_veto_tests.jl` |
| `chaos_engineering.jl` | Julia | Latency/resource exhaustion simulation | `julia/chaos_engineering.jl` |

## Deliverables

| File | Description |
|------|-------------|
| `security_assurance.md` | Veto Gate success rate tracking |
| `coverage_report.md` | kernel.rs path coverage analysis |

## Attack Vectors Tested

### ✅ Passing Tests
1. **LEP negativity bypass** - Negative/NaN/zero priority values
2. **Unknown identity veto** - Fail-closed for unknown identities  
3. **Missing LEP veto** - Missing priority/reward/risk fields

### ⏳ Pending Tests (requires mock/isolation)
1. Gate 2 (Isolation) failure scenarios
2. Gate 5 (High-risk path) kill chain
3. Concurrent race conditions with initialize()