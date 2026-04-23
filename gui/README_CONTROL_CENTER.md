# ITHERIS Control Center v3.0

A comprehensive control center for the ITHERIS sovereign AI system.

## Features

### 🗨️ Chat Interface
- Real-time conversation with the Julia Cognitive Brain
- Command mode (`/help`, `/status`, `/logs`, `/capability`)
- Message history with kernel decision metadata
- Wake word support ("Itheris...")

### 🖥️ System Control
- Process manager with kill functionality
- Service management (coming in Phase 2)
- Network connections (coming in Phase 2)
- File browser (coming in Phase 2)

### 🔒 Security Control
- IP banning and blacklist management
- Scope rule viewer
- Emergency lockdown activation
- Security event log

### 📡 IoT & Automation
- Device management (coming in Phase 3)
- Manual device control (coming in Phase 3)
- Scheduled tasks (coming in Phase 3)

### 🧠 Brain & Kernel Control
- Trust level override (T:0 to T:4)
- LEP (Law Enforcement Point) parameter tuning
- Capability enable/disable
- Brain memory reset
- Training mode toggle

### 📊 Status Dashboard
- System health indicators
- Consciousness metrics (Φ, MCAI, GWS, WMC, BCI, TCS)
- Kernel statistics
- Hardware status

### 📝 Log Viewer
- Structured log display
- Level filtering
- Search functionality

### ⚙️ Settings
- Connection settings (ports, host)
- Theme selection
- Real-time configuration

## Architecture

```
┌─────────────────────────────────────────────────────────────────────────┐
│                     ITHERIS CONTROL CENTER v3.0                          │
│                                                                          │
│  ┌────────────┐ ┌────────────┐ ┌────────────┐ ┌────────────┐          │
│  │   Chat     │ │   System   │ │  Security  │ │   Brain    │          │
│  │   Panel    │ │   Panel    │ │   Panel    │ │   Panel    │          │
│  └─────┬──────┘ └─────┬──────┘ └─────┬──────┘ └─────┬──────┘          │
│        │              │              │              │                  │
│  ┌─────┴──────────────┴──────────────┴──────────────┴─────┐            │
│  │              Navigation Sidebar                        │            │
│  └────────────────────────────────────────────────────────┘            │
└─────────────────────────────┬───────────────────────────────────────────┘
                              │
        ┌─────────────────────┴─────────────────────┐
        │         ZMQ (5555, 5556) │ HTTP (8080)    │
        └─────────────────────┬─────────────────────┘
                              │
┌─────────────────────────────┼───────────────────────────────────────────┐
│                     ITHERIS DAEMON (Rust)                              │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐                  │
│  │   Julia     │  │    Rust     │  │   HTTP API   │                  │
│  │   Brain     │←→│   Warden    │←→│   Server     │                  │
│  └─────────────┘  └─────────────┘  └─────────────┘                  │
└───────────────────────────────────────────────────────────────────────┘
```

## Installation

### Prerequisites
- Python 3.8+
- ITHERIS daemon running

### Install Dependencies

```bash
cd /home/badra/projectx/gui
pip3 install -r requirements.txt
```

### Optional Features

```bash
# Wake word detection
pip3 install sounddevice openwakeword moonshine-onnx

# Enhanced process monitoring
pip3 install psutil
```

## Usage

### Quick Start

```bash
cd /home/badra/projectx/gui
./launch_control_center.sh
```

### Advanced Options

```bash
# Custom daemon host
./launch_control_center.sh --host 192.168.1.100

# Custom ports
./launch_control_center.sh --chat-port 5556 --http-port 8081

# Skip dependency check
./launch_control_center.sh --skip-deps
```

### Manual Launch

```bash
cd /home/badra/projectx/gui
python3 itheris_gui_expanded.py
```

## Command Reference

### Chat Commands

| Command | Description |
|---------|-------------|
| `/help` | Show available commands |
| `/status` | Switch to status dashboard |
| `/logs [n]` | Show last n log entries |
| `/capability <name> [params]` | Execute a capability |

## Trust Levels

| Level | Name | Description |
|-------|------|-------------|
| T:0 | CRITICAL | Maximum restrictions |
| T:1 | LIMITED | Basic operation (default) |
| T:2 | MODERATE | Standard capabilities |
| T:3 | HIGH | Extended privileges |
| T:4 | SOVEREIGN | Full autonomous operation |

## LEP Parameters

The Law Enforcement Point equation:
```
score = priority × (reward - risk)
```

Adjustable parameters:
- **Veto Threshold**: Risk score threshold for blocking (0.0-1.0)
- **Priority Weight**: Task priority multiplier (0.0-2.0)
- **Reward Weight**: Expected reward weight (0.0-2.0)
- **Risk Weight**: Risk penalty weight (0.0-2.0)

## Files

| File | Description |
|------|-------------|
| `itheris_gui_expanded.py` | Main control center application |
| `api_client.py` | HTTP API client module |
| `launch_control_center.sh` | Launcher script |
| `requirements.txt` | Python dependencies |

## Version History

- **v3.0.0**: Control Center - Full dashboard with 8 panels
- **v2.0.0**: Enhanced GUI with metrics and approval gates
- **v1.1.0**: Added Kernel Veto Risk bar and Trust Level badge
- **v1.0.0**: Initial release - basic chat and log viewing
