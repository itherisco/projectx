# Hardware Fail-Closed Architecture Specification

**Version:** 1.0  
**Date:** 2026-04-11  
**Status:** Specification Document  
**Target:** Production Hardware Integration

---

## Executive Summary

This specification defines the hardware fail-closed architecture for ITHERIS, addressing the gap identified in CRITICAL-3: *"Software watchdog cannot trigger on kernel crash; no GPIO lockdown mechanism."*

The architecture provides hardware-level safety triggers that operate independently of the software stack, ensuring system shutdown even in the event of kernel panic or catastrophic software failure.

---

## Requirements

### Functional Requirements

| ID | Requirement | Priority | Verification |
|----|-------------|----------|--------------|
| HW-01 | Hardware watchdog must trigger within 5 seconds of software heartbeat loss | Critical | Test with disabled heartbeat |
| HW-02 | Emergency shutdown must cut main power within 100ms of trigger | Critical | Oscilloscope measurement |
| HW-03 | Fail-closed state must be hardware-maintained without software intervention | Critical | Test with kernel panic simulation |
| HW-04 | GPIO-based safety interlocks must prevent unauthorized system restart | High | Security audit |
| HW-05 | Watchdog must provide early warning (grace period) before shutdown | Medium | Timing verification |

### Safety Integrity Level

- **Target SIL:** SIL-2 (IEC 61508)
- **Required FIT:** < 1000 (failures per billion hours)
- **Diagnostic Coverage:** > 90%

---

## Architecture Overview

```
┌─────────────────────────────────────────────────────────────────────────┐
│                         HARDWARE FAIL-CLOSED SYSTEM                       │
├─────────────────────────────────────────────────────────────────────────┤
│                                                                         │
│  ┌──────────────┐    ┌──────────────┐    ┌──────────────┐              │
│  │   SOFTWARE   │    │   HARDWARE   │    │    POWER     │              │
│  │   LAYER      │───▶│   WATCHDOG   │───▶│   CONTROL    │              │
│  │              │    │              │    │              │              │
│  │ • Cognitive  │    │ • MCU (STM32)│    │ • Relay      │              │
│  │ • Kernel     │    │ • Timer      │    │   Control    │              │
│  │ • Warden     │    │ • GPIO       │    │ • Cutoff     │              │
│  └──────────────┘    └──────────────┘    └──────────────┘              │
│         │                   │                   │                       │
│         │ Heartbeat         │ Trigger          │ Shutdown               │
│         │ (1 Hz)            │ Signal          │ Signal                 │
│         │                   │                   │                       │
│  ╔══════╧═══════════════════╧═══════════════════╧══════╗                │
│  ║              INDEPENDENT HARDWARE LAYER              ║                │
│  ║  (Operates even during kernel panic/soft failure)   ║                │
│  ╚══════════════════════════════════════════════════════╝                │
│                                                                         │
└─────────────────────────────────────────────────────────────────────────┘
```

---

## Hardware Components

### 1. Microcontroller Unit (MCU)

**Recommended:** STM32F4 series or Raspberry Pi RP2040

**Responsibilities:**
- Heartbeat monitoring (independent of main CPU)
- Watchdog timer management
- GPIO safety interlock control
- Power relay control
- State machine management

**Specifications:**
- Operating voltage: 3.3V/5V
- Watchdog timer resolution: 1ms
- GPIO outputs: 5 (4 relay control + 1 status)
- Communication: UART/I2C/SPI to main system
- Independent power domain

### 2. Power Control Subsystem

**Components:**
- Main power relay (contactor rated for system load + 50%)
- Soft-shutdown relay (triggers graceful shutdown sequence)
- Emergency cutoff relay (hard power cut)
- Current monitoring (for fault detection)

**Timing:**
- Soft-shutdown trigger: T+0ms
- Emergency cutoff: T+5s (if soft shutdown fails)
- Total shutdown time: <100ms from trigger signal

### 3. GPIO Safety Interlocks

**Physical Requirements:**
- 4x GPIO outputs to power control
- 2x GPIO inputs (safety key switch, manual override)
- 1x GPIO output (status LED)
- All GPIO isolated via optocouplers

**Safety Key Switch:**
- Physical key required for system restart
- Prevents automatic restart after emergency shutdown
- Records restart events in EEPROM

---

## Communication Protocol

### Heartbeat Protocol

```
SOFTWARE LAYER                    HARDWARE WATCHDOG
       │                                   │
       │── HEARTBEAT (1 Hz) ──────────────▶│
       │   {                              │
       │     "seq": N,                    │
       │     "hash": HMAC(state),         │
       │     "timestamp": unix_ms,        │
       │     "status": "healthy"          │
       │   }                              │
       │                                   │
       │◀── ACK (optional) ───────────────│
       │   {                              │
       │     "seq": N,                    │
       │     "watchdog_status": "armed",  │
       │     "time_to_trigger_ms": 4000   │
       │   }                              │
       │                                   │
```

### Trigger Conditions

| Condition | Action | Grace Period |
|-----------|--------|--------------|
| Missing heartbeat (3 consecutive) | Trigger soft shutdown | 0ms |
| Invalid heartbeat (HMAC failure) | Immediate soft shutdown | 0ms |
| Kernel panic GPIO signal | Emergency cutoff | 0ms |
| Current overload detected | Emergency cutoff | 0ms |
| Manual emergency stop | Emergency cutoff | 0ms |

---

## State Machine

```
                    ┌─────────────┐
                    │   POWER     │
         ┌─────────│    OFF      │◀────────┐
         │         └─────────────┘         │
         │              │                   │
         │              │ Key Switch +      │
         │              │ Power On          │
         │              ▼                   │
         │         ┌─────────────┐         │
         │         │  INITIALIZING  │      │
         │         └─────────────┘         │
         │              │                   │
         │              │ Setup Complete    │
         │              ▼                   │
         │    ┌───────────────────────┐    │
         └───▶│      ARMED (normal)    │────┘
              └───────────────────────┘
                         │
              Heartbeat  │  Missed
              Received   │  3×
                         ▼
              ┌───────────────────────┐
              │   SOFT SHUTDOWN       │
              │  (Graceful Stop)      │
              └───────────────────────┘
                         │
              Success    │   Failure/Timeout
                         ▼
              ┌───────────────────────┐
              │  EMERGENCY CUTOFF     │
              │   (Hard Power Cut)    │
              └───────────────────────┘
                         │
                         │ Key Switch Reset
                         ▼
                    ┌─────────────┐
                    │   LOCKED    │
                    │   STATE     │
                    └─────────────┘
```

---

## PCB Integration Specification

### Board Layout Requirements

- **Isolation:** MCU on isolated power domain with galvanic isolation from main system
- **Watchdog crystal:** Independent 8MHz crystal (not derived from main system clock)
- **Reset circuitry:** Hardware reset switch directly on MCU
- **Debug interface:** JTAG/SWD header (accessible during development only)
- **Status indicators:** LEDs for: Power, Armed, Shutdown Active, Fault

### Connector Pinout

| Pin | Function | Direction | Notes |
|-----|----------|-----------|-------|
| 1 | +5V Power | Input | MCU power |
| 2 | GND | - | Common ground |
| 3 | Heartbeat RX | Input | UART from main system |
| 4 | Heartbeat TX | Output | UART to main system |
| 5 | Kernel Panic | Input | GPIO from main system |
| 6 | Main Relay | Output | Relay coil driver |
| 7 | Soft-Stop Relay | Output | Relay coil driver |
| 8 | Emergency Relay | Output | Relay coil driver |
| 9 | Status LED | Output | Status indicator |
| 10 | Key Switch | Input | Safety key input |

---

## Software Interface

### MCU Firmware (C/Arduino)

```c
// Core state machine
enum SystemState {
    STATE_POWER_OFF,
    STATE_INITIALIZING,
    STATE_ARMED,
    STATE_SOFT_SHUTDOWN,
    STATE_EMERGENCY_CUTOFF,
    STATE_LOCKED
};

// Watchdog configuration
#define HEARTBEAT_TIMEOUT_MS 5000
#define GRACE_PERIOD_MS 1000
#define MAX_MISSED_HEARTBEATS 3

// Main loop
void loop() {
    check_heartbeat();
    update_state_machine();
    control_relays();
    update_status_leds();
}
```

### Julia Interface (Main System)

```julia
module HardwareWatchdog

using LibSerialPort

struct WatchdogInterface
    port::SerialPort
    armed::Bool
end

function send_heartbeat(wd::WatchdogInterface, state_hash::Vector{UInt8})
    # Send signed heartbeat every 1 second
    message = Dict(
        "seq" => wd.sequence,
        "hash" => bytes2hex(state_hash),
        "timestamp" => time(),
        "status" => "healthy"
    )
    
    write(wd.port, JSON3.write(message) * "\n")
    wd.sequence += 1
end

end
```

---

## Verification & Testing

### Hardware-in-Loop Tests

1. **Normal Operation Test:** Verify heartbeat reception and armed state
2. **Missed Heartbeat Test:** Simulate 3 missed heartbeats, verify soft shutdown
3. **Kernel Panic Test:** Simulate kernel panic GPIO signal, verify emergency cutoff
4. **Power Loss Test:** Verify MCU battery backup maintains state
5. **Recovery Test:** Verify system restart requires safety key

### Acceptance Criteria

| Test | Criteria | Status |
|------|----------|--------|
| Watchdog Response Time | < 5s from heartbeat loss | ⬜ |
| Emergency Cutoff Time | < 100ms from trigger | ⬜ |
| Key Switch Lockout | Requires physical key for restart | ⬜ |
| Current Overload | Triggers cutoff at 110% rated current | ⬜ |
| Temperature Monitor | Triggers warning at 70°C, cutoff at 85°C | ⬜ |

---

## Production Integration

### Manufacturing Requirements

- **PCB:** 4-layer board with isolated power planes
- **Assembly:** ISO 9001 certified facility
- **Testing:** 100% functional test before shipment
- **Documentation:** Complete BOM, schematics, test procedures

### Deployment Checklist

- [ ] Hardware watchdog PCB fabricated and tested
- [ ] MCU firmware flashed and verified
- [ ] Integration tested with target hardware
- [ ] Safety key switch installed and labeled
- [ ] Emergency procedures documented
- [ ] Maintenance schedule established

---

## References

- IEC 61508: Functional Safety of Electrical/Electronic/Programmable Electronic Safety-Related Systems
- STM32F4 Reference Manual
- ITHERIS System Architecture Document
- PHASE7_CRITICAL_REMEDIATION_PLAN.md (CRITICAL-3)

---

*This document completes the specification for CRITICAL-3 hardware fail-closed architecture.*
