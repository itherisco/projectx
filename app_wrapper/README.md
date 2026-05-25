# ITHERIS Sovereign Gateway Wrapper

A high-performance, secure API gateway that exposes the ITHERIS kernel
for desktop application interaction while maintaining air-gapped security.

## Architecture

```
┌─────────────────┐     WebSocket/HTTP      ┌─────────────────┐
│  Tauri/Electron │◄────────────────────────┤   FastAPI App   │
│    Frontend     │                         │  (localhost:8000)│
└─────────────────┘                         └────────┬────────┘
                                                      │
                                                Unix Socket
                                          /run/itheris/itheris.sock
                                                      │
                                                ┌─────▼─────┐
                                                │  Kernel   │
                                                │  (Warden) │
                                                └───────────┘
```

## Quick Start

```bash
# Install dependencies
pip install -r requirements.txt

# Start the wrapper (requires running daemon)
python app_wrapper.py

# Or with uvicorn directly
uvicorn app_wrapper:app --host 127.0.0.1 --port 8000
```

## API Endpoints

| Endpoint | Method | Description |
|----------|--------|-------------|
| `/api/status` | GET | System health status |
| `/api/command` | POST | Execute command on Julia Cortex |
| `/api/action/respond` | POST | Approve/deny kernel actions |
| `/api/telemetry` | GET | Consciousness metrics |
| `/api/intercept/pending` | GET | Pending approval list |
| `/ws/telemetry` | WS | Real-time metrics stream |
| `/ws/intercept` | WS | Action intercept notifications |

## Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `ITHERIS_SOCKET_PATH` | `/run/itheris/itheris_actions.sock` | Unix socket path |

## Frontend Reference

See `FRONTEND_DESIGN.md` for React/Tauri component specifications.
