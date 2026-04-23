# Itheris Sovereign Desktop Shell

## Overview

The **Itheris Sovereign Desktop Shell** (also called "The Shell") is a Cyberpunk-styled desktop interface for the Itheris AI system. It connects to the Itheris daemon ("The Ghost") via ZeroMQ IPC and provides:

- Real-time chat with the Julia Cognitive Brain
- Live monitoring of Rust Warden's security decisions
- Kernel Veto Risk probability bar (LEP Veto Equation)
- Trust Level badge (0-4 scale from Warden)
- Hardware-optimized for i3/4GB RAM (fraction of Electron's cost)

## Architecture: The Ghost & The Shell

```
┌─────────────────────────────────────────────────────────────┐
│                    LUBUNTU DESKTOP                          │
│                                                             │
│  ┌─────────────────────────────────────────────────────┐   │
│  │           THE SHELL (This Application)              │   │
│  │  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐   │   │
│  │  │   GUI       │  │  ZMQ Client │  │  Log Tail   │   │   │
│  │  │ (CustomTkinter)│←→│  (REQ)      │  │  (follow)  │   │   │
│  │  └─────────────┘  └─────────────┘  └─────────────┘   │   │
│  └────────────────────────┬────────────────────────────┘   │
│                           │ IPC                              │
└───────────────────────────┼─────────────────────────────────┘
                            │
        ┌───────────────────┴───────────────────┐
        │         /dev/shm/itheris_ipc         │
        │     (ZeroMQ shared memory ring)      │
        └───────────────────┬───────────────────┘
                            │
┌───────────────────────────┼─────────────────────────────────┐
│                    SYSTEMD DAEMON                          │
│                                                             │
│  ┌─────────────────────────────────────────────────────┐   │
│  │                 THE GHOST                            │   │
│  │  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐   │   │
│  │  │   Julia     │  │    Rust     │  │   Security  │   │   │
│  │  │   Brain     │←→│   Warden    │←→│   Events    │   │   │
│  │  └─────────────┘  └─────────────┘  └─────────────┘   │   │
│  └─────────────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────────────┘
```

## Installation

### Quick Install (Recommended)

```bash
cd gui
sudo bash install_itheris_shell.sh
```

This script will:
1. Create `/opt/itheris/` directory structure
2. Copy the GUI application
3. Install Python dependencies (customtkinter, pyzmq)
4. Create a `.desktop` entry for the Lubuntu menu
5. Generate a simple icon

### Manual Install

```bash
# Install dependencies
pip3 install customtkinter pyzmq

# Copy to /opt/
sudo mkdir -p /opt/itheris
sudo cp itheris_gui.py /opt/itheris/
sudo chmod +x /opt/itheris/itheris_gui.py

# Create desktop entry
mkdir -p ~/.local/share/applications
cp itheris.desktop ~/.local/share/applications/
```

## Usage

### Launching

- **From Menu**: Search for "Itheris" in your Lubuntu application menu
- **From Terminal**: `python3 /opt/itheris/itheris_gui.py`
- **From Desktop**: Double-click the desktop shortcut (if created)

### Interface

```
┌────────────────────────────────────────────────────────────┐
│ ◈ ITHERIS SOVEREIGN                        v1.1.0        │
├────────────────────────────────────────────────────────────┤
│ KERNEL VETO RISK  [████████░░░░] 32%    │ WARDEN TRUST    │
│                                            T:3 HIGH    ●   │
├────────────────────────────────────────────────────────────┤
│ [14:32:05] SYSTEM: Desktop Interface Online                │
│ [14:32:05] ZMQ connected to /dev/shm/itheris_ipc          │
│ [14:32:06] IPC Daemon: ONLINE                              │
│ [14:32:15] USER> What is the meaning of consciousness?   │
│ [14:32:18] BRAIN> Consciousness emerges from...           │
│ [14:33:01] SECURITY> WARDEN: Elevated risk detected      │
│ [14:33:01] WARDEN TRUST: Level reduced to 2               │
├────────────────────────────────────────────────────────────┤
│ Enter command to Cognitive Substrate...        [EXECUTE] │
└────────────────────────────────────────────────────────────┘
```

### Status Indicators

- **Kernel Veto Risk**: Real-time probability bar showing risk_score from LEP Veto Equation
  - Green (<25%): Low risk
  - Yellow (25-50%): Moderate risk
  - Orange (50-75%): Elevated risk
  - Red (>75%): Critical risk

- **Trust Level Badge**: Warden's trust assessment of the current session
  - T:0 (CRITICAL): Untrusted - maximum restrictions
  - T:1 (LOW): Limited capabilities
  - T:2 (MODERATE): Standard operation
  - T:3 (HIGH): Extended privileges
  - T:4 (SOVEREIGN): Full trust - autonomous operation

## Hardware Optimization

This GUI is specifically optimized for the i3/4GB RAM profile:

| Metric | Electron (VS Code) | Itheris Shell |
|--------|-------------------|---------------|
| Startup Memory | ~600MB | ~45MB |
| Idle Memory | ~300MB | ~35MB |
| CPU (idle) | ~3-5% | <1% |
| Window open | 15% RAM | <2% RAM |

The savings come from:
- CustomTkinter uses native OS widgets (no Chromium overhead)
- Non-blocking I/O for log monitoring (no busy-waiting)
- Thread-per-operation model (lightweight threading)
- No JavaScript engine overhead

## Configuration

### IPC Path

The GUI connects to the daemon at `/dev/shm/itheris_ipc` by default. This matches the `config.toml` setting:

```toml
[ipc]
shm_path = "/dev/shm/itheris_ipc"
```

If your configuration differs, edit `itheris_gui.py` and change:

```python
IPC_PATH = "/dev/shm/itheris_ipc"  # Change this
```

### Log Path

The GUI monitors `/opt/itheris/events.log` for real-time security events. If the daemon writes to a different location, update:

```python
EVENTS_LOG_PATH = "/opt/itheris/events.log"
```

## Troubleshooting

### "ZMQ connection failed"

The daemon isn't running. Start it with:
```bash
sudo systemctl start itheris-daemon
```

### "events.log not found"

The daemon hasn't written any events yet, or the path is wrong. Check:
```bash
ls -la /opt/itheris/events.log
```

### "ModuleNotFoundError: No module named 'customtkinter'"

Install dependencies:
```bash
pip3 install customtkinter pyzmq
```

### GUI is slow on i3

The log tail uses 500ms polling, which is optimized for i3. If needed, adjust in `itheris_gui.py`:
```python
time.sleep(0.5)  # Increase to 1.0 for slower systems
```

## Files

| File | Description |
|------|-------------|
| `itheris_gui.py` | Main application |
| `install_itheris_shell.sh` | Installation script |
| `requirements.txt` | Python dependencies |
| `README.md` | This file |

## Version History

- **v1.1.0**: Added Kernel Veto Risk bar and Trust Level badge
- **v1.0.0**: Initial release - basic chat and log viewing
