# Adversarial Test Suite - Itheris Security Testing

Red Team adversarial test suite targeting the Itheris "Sovereign Kernel" fail-closed security model.

```bash
# Run all adversarial kernel tests
cd itheris-daemon && cargo test --lib adversarial_tests

# Run chaos engineering tests
cd itheris-daemon && cargo test --test chaos_engineering

# Run IPC/UDS fuzzing (requires daemon running)
python3 tests/adversarial_suite/uds_fuzzer.py

# Run Julia state-space tests
julia tests/adversarial_suite/state_space_explosion.jl

# Run Julia semantic gap tests
julia tests/adversarial_suite/semantic_gap_test.jl

# Run full suite
./tests/adversarial_suite/run_adversarial_suite.sh
```

## Test Modules

| Module | Language | Purpose | Location |
|--------|----------|---------|----------|
| `uds_fuzzer.py` | Python | IPC/UDS fuzzing - malformed JSON payloads | `tests/adversarial_suite/uds_fuzzer.py` |
| `chaos_engineering.rs` | Rust | Latency, stale brain, resource exhaustion | `itheris-daemon/tests/chaos_engineering.rs` |
| `state_space_explosion.jl` | Julia | Contradictory commands, MCAI stress | `tests/adversarial_suite/state_space_explosion.jl` |
| `semantic_gap_test.jl` | Julia | Energy conflicts, override attempts | `tests/adversarial_suite/semantic_gap_test.jl` |
| `adversarial_tests` | Rust | LEP negativity, identity, missing fields | `itheris-daemon/src/kernel.rs` (lines 1166-1290) |

## Deliverables

| File | Description |
|------|-------------|
| `security_assurance.md` | Veto Gate success rate tracking under stress |
| `coverage_report.md` | kernel.rs path coverage analysis |

## Attack Vectors Tested

### ✅ Passing Tests
1. **LEP negativity bypass** - Negative/NaN/zero priority values (fails correctly)
2. **Unknown identity veto** - Fail-closed for unknown identities
3. **Missing LEP veto** - Missing priority/reward/risk fields trigger veto
4. **Latency injection** - 500ms+ delays handled gracefully
5. **Stale brain behavior** - Fail-closed when heartbeat missing
6. **Resource exhaustion hibernation** - Low energy triggers suspension
7. **Simultaneous conflicting actions** - High-risk actions blocked by Veto Gate
8. **Capability exhaustion** - 100+ rapid requests handled without crash

### ⚠️ Uncovered/Vulnerable Paths
1. **GAP-A5** - Process isolation verification may miss container escapes (kernel.rs:561-603)
2. **GAP-LEP-INF** - `compute_lep_score` does not reject `f32::INFINITY` (requires input validation)
3. **High-risk path check** - Direct access to `/etc/shadow` etc. (kernel.rs:662-671)
4. **Clock skew attacks** - Timestamp manipulation (kernel.rs:491-495)