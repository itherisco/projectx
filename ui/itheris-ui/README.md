# Itheris UI Bridge - Non-Blocking Async IPC

## Architecture

This implements the Split-Process Stream architecture described in the architecture document:

```
┌────────────────────────────────────────────────────────┐
│                   RUST WARDEN DAEMON                     │
│  - Unix Socket: /run/itheris/itheris.sock (main IPC)    │
│  - Broadcast telemetry on tcp://*:5556 (ZMQ PUB)        │
│  - Receives commands on tcp://*:5555 (ZMQ REP)         │
└───────────────────────────┬────────────────────────────┘
                            │ (Non-Blocking Async IPC)
                            ▼
┌────────────────────────────────────────────────────────┐
│                   PYTHON UI REACTOR                      │
│  - Non-blocking asyncio loop                              │
│  - SUB socket receives telemetry (non-blocking)            │
│  - REQ socket sends commands                             │
│  - Unix Socket: /run/itheris/itheris.sock (comm TUI)    │
└───────────────────────────┬────────────────────────────┘
                            ▼
              ┌─────────────────────────────┐
              │   UNIFIED VISUAL INTERFACE  │
              └─────────────────────────────┘
```

## Files

- `bridge.py` - Python async ZMQ client for connecting to Rust daemon
- (Coming soon) TUI interface using the bridge

## Usage

### Starting the Rust Daemon

```bash
cd itheris-daemon
cargo run --release
```

The daemon starts ZMQ servers:
- Port 5556: Telemetry broadcast (PUB socket) - for Python UI
- Port 5555: Command channel (REP socket) - for Python UI
- `/run/itheris/itheris.sock`: Unix socket for Rust TUI comm

### Running the Python Demo

```bash
pip install pyzmq

cd ui/itheris-ui
python bridge.py
```

### Running the Rust TUI

```bash
cd ui/itheris-comm
cargo run --release
```

## Telemetry Format

The Rust daemon broadcasts a `TelemetryPacket` every 200ms:

```json
{
  "timestamp": "2024-01-15T10:30:00Z",
  "health": {
    "cpu_usage_percent": 15.2,
    "memory_used_percent": 45.0,
    "memory_used_kb": 1850000,
    "memory_total_kb": 4000000,
    "julia_status": "healthy",
    "julia_healthy": true,
    "kernel_healthy": true,
    "cycle_count": 42,
    "trust_level": "TRUST_STANDARD",
    "alert_level": "normal"
  },
  "metrics": {
    "phi": 0.75,
    "mcai": 0.15,
    "gws": 0.65,
    "wmc": 0.80,
    "bci": 0.70,
    "tcs": 0.60,
    "cycle_count": 42
  }
}
```

## Why This Architecture Works

1. **UI Never Crashes**: The UI runs as an independent process, never touching the daemon's terminal stdin/stdout
2. **Non-Blocking**: Python's asyncio loop reads from ZMQ without freezing the window
3. **Split-Process**: Rust handles telemetry aggregation, Python handles rendering
4. **Instant Connection**: ZMQ provides immediate telemetry pulses without window freezing