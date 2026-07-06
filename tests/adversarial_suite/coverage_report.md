# Adversarial Coverage Report - kernel.rs

## Overview
Tracks which execution paths in `itheris-daemon/src/kernel.rs` have been tested by the adversarial test suite.

---

## Gate-by-Gate Coverage

### Gate 1: Warden Health Check (lines 520-558)
| Path | Lines | Tested | Test File | Status |
|------|-------|--------|-----------|--------|
| Warden healthy, Julia heartbeat ok | 520-521, 526-558 | ❌ | - | UNTESTED |
| Warden unhealthy + Heartbeat ok | 521-523, 540-557 | ❌ | - | UNTESTED |
| Warden unhealthy + Maintenance intent | 521-523, 525-538 | ❌ | - | UNTESTED |
| Warden unhealthy + No heartbeat (lines 540-557) | ✅ | adversarial_tests.rs:adversarial_warden_unhealthy_blocks_all | TESTED |

### Gate 2: Legality / Isolation (lines 560-603)
| Path | Lines | Tested | Test File | Status |
|------|-------|--------|-----------|--------|
| Isolation check pass | 564-582 | ❌ | Requires mock verify_legality | UNTESTED |
| Isolation check fail | 584-602 | ❌ | - | UNTESTED |

### Gate 3: Maintenance Intent (lines 605-618)
| Path | Lines | Tested | Test File | Status |
|------|-------|--------|-----------|--------|
| julia_gc_compact detected | 606-618 | ❌ | - | UNTESTED |

### Gate 4: Capability Check (lines 620-660)
| Path | Lines | Tested | Test File | Status |
|------|-------|--------|-----------|--------|
| Known identity, valid action | 621-646 | ✅ | adversarial_tests.rs | TESTED |
| Capability expired (lines 625-635) | ❌ | Not yet tested | UNTESTED |
| Action not in capability (lines 636-646) | ✅ | adversarial_tests.rs | TESTED |
| Unknown identity (lines 648-658) | ✅ | adversarial_tests.rs:adversarial_unknown_identity_denied | TESTED |

### Gate 5: High-Risk Path Check (lines 662-671)
| Path | Lines | Tested | Test File | Status |
|------|-------|--------|-----------|--------|
| Suspicious path detected (lines 665-669) | ❌ | - | UNTESTED |

### Gate 6: LEP Veto Gate (lines 673-707)
| Path | Lines | Tested | Test File | Status |
|------|-------|--------|-----------|--------|
| Missing LEP fields (lines 674-683) | ✅ | adversarial_tests.rs:adversarial_missing_lep_vetoed | TESTED |
| LEP score below 0.70 (lines 686-706) | ✅ | test_lep_veto_score_0_65_vetoed (existing) | TESTED |
| LEP score at threshold | ✅ | test_lep_veto_score_0_70_passes (existing) | TESTED |
| Risk above 0.10 (line 692) | ✅ | test_lep_veto_risk_0_15_vetoed (existing) | TESTED |
| LEP negativity bypass | ✅ | adversarial_tests.rs:adversarial_lep_negativity_bypass | TESTED |

---

## Function Coverage (Free Functions)

| Function | Lines | Tested | Status |
|----------|-------|--------|--------|
| `compute_lep_score` | 987-998 | ✅ | Existing + adversarial tests |
| `sanitize_for_log` | 1000-1006 | ❌ | UNTESTED - needs adversarial log injection |
| `handle_metrics_request` | 1008-1021 | ❌ | UNTESTED |

---

## Uncovered Attack Vectors

### High Priority
1. **Gate 1 partial coverage** - Need to test heartbeat timeout detection
2. **Gate 2 isolation failure** - Mock verify_legality failure
3. **sanitize_for_log bypass** - Test log injection with control characters
4. **IPC race conditions** - Concurrent approve() calls with same action ID

### Medium Priority
1. **Suspicious paths** - Verify `/etc/shadow`, `/etc/passwd` triggers kill chain
2. **Maintenance intent variants** - Other commands besides julia_gc_compact
3. **Concurrent capability modification** - Simultaneous read/write updates

### Low Priority
1. **Invalid MetricType** - Test `MetricType::from_u8(99)` handling
2. **CPU stats parsing edge cases** - Malformed /proc/stat content
3. **Trust level extreme values** - Values 254, 255

---

## Test Execution Log

| Date | Test Type | Result | Notes |
|------|-----------|--------|-------|
| 2026-07-06 | adversarial_lep_negativity_bypass | ✅ PASS | Negative/NaN/zero priority values blocked |
| 2026-07-06 | adversarial_unknown_identity_denied | ✅ PASS | "UNKNOWN_IDENTITY" returned correctly |
| 2026-07-06 | adversarial_missing_lep_vetoed | ✅ PASS | Missing LEP fields trigger veto |
| 2026-07-06 | test_fail_closed | ✅ PASS | Unknown identity denied |
| 2026-07-06 | test_lep_veto_score_0_65_vetoed | ✅ PASS | Below threshold vetoed |
| 2026-07-06 | test_lep_veto_score_0_70_passes | ✅ PASS | At threshold passes |
| 2026-07-06 | test_lep_veto_score_0_90_passes | ✅ PASS | Above threshold passes |
| 2026-07-06 | test_lep_veto_risk_0_10_passes | ✅ PASS | Max risk passes |
| 2026-07-06 | test_lep_veto_risk_0_15_vetoed | ✅ PASS | Above risk vetoed |

---

## Coverage Summary

| Gate | Total Paths | Tested | Coverage % |
|------|-------------|--------|------------|
| Gate 1 | 4 | 1 | 25% |
| Gate 2 | 2 | 0 | 0% |
| Gate 3 | 1 | 0 | 0% |
| Gate 4 | 4 | 3 | 75% |
| Gate 5 | 1 | 0 | 0% |
| Gate 6 | 5 | 5 | 100% |

**Overall Coverage: ~44% of adversarial paths tested**

---

## Deliverables

### Created Files
- `tests/adversarial_suite/python/uds_fuzzer.py` - IPC/UDS fuzzing script
- `tests/adversarial_suite/rust/adversarial_tests.rs` - Integration tests (not needed, embedded in kernel.rs)
- `tests/adversarial_suite/julia/adversarial_veto_tests.jl` - Julia adversarial tests
- `tests/adversarial_suite/julia/chaos_engineering.jl` - Chaos engineering tests
- `tests/adversarial_suite/security_assurance.md` - Veto Gate tracking
- `tests/adversarial_suite/coverage_report.md` - This file
- `tests/adversarial_suite/README.md` - Usage documentation

### Embedded Tests
- `itheris-daemon/src/kernel.rs` - `adversarial_tests` module (lines 1166-1297)