# ITHERIS Sovereign Gateway - Frontend Design Specification

## Architecture Overview

The frontend is a Tauri (Rust) / React (TypeScript) desktop application that
connects to the local FastAPI gateway via HTTP/WebSocket.

```
┌─────────────────┐     HTTP/WebSocket      ┌─────────────────┐
│   Tauri/Rust    │◄────────────────────────┤  FastAPI Server │
│   Frontend      │                         │  (localhost:8000)│
│                 │                         │                 │
│  React + Vite   │     Unix Socket         │   IPC Socket    │
└────────┬────────┘◄────────────────────────┤ /run/itheris/   │
         │                                   │ itheris.sock    │
         │                                   └────────┬────────┘
         │                                              │
         │                                   ┌──────────▼──────────┐
         │                                   │  Rust Warden Daemon │
         │                                   │        (kernel)     │
         │                                   └─────────────────────┘
         │
         ▼
  User Interaction
```

---

## Panel 1: Command Terminal

### Purpose
Direct interface to the Julia Cortex for executing cognitive commands.

### UI Components
```tsx
<CommandTerminal>
  ┌─────────────────────────────────────────────────────────────┐
  │ > Analyze network traffic patterns in workspace/capture.pcap │
  │                                                             │
  │ ITHERIS: Found 3 anomalous connection patterns. Details:    │
  │ - 192.168.1.42: Suspicious outbound to 52.85.118.70:443      │
  │ - Pattern matches known C2 signature                         │
  └─────────────────────────────────────────────────────────────┘
  [ Type command...                                         ][Send]
</CommandTerminal>
```

### API Integration
```typescript
// POST /api/command
{
  command: "Analyze network traffic patterns in workspace/capture.pcap",
  session_id: "user-session-123"
}

// Response
{
  success: true,
  result: "Found 3 anomalous connection patterns...",
  execution_id: "uuid-v4"
}
```

### Code Structure
```tsx
// src/components/CommandTerminal.tsx
export const CommandTerminal: React.FC = () => {
  const [input, setInput] = useState("");
  const [history, setHistory] = useState<CommandEntry[]>([]);
  const [loading, setLoading] = useState(false);
  
  const executeCommand = async () => {
    setLoading(true);
    await fetch("/api/command", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ command: input }),
    });
    setLoading(false);
  };
};
```

---

## Panel 2: Telemetry Hub

### Purpose
Real-time visualization of consciousness metrics and system health.

### UI Components
```tsx
<TelemetryHub>
  ┌─────────────────────────────────────────────────────────────┐
  │  Consciousness Metrics                         │ Alert: NORMAL│
  │  ┌─────────────────────────────────────────────────────────┐│
  │  │ Φ (Integrated Information):  ████████░░░░ 75.0%          ││
  │  │ MCAI (Model Confidence):    ████████████░ 82.0%         ││
  │  │ GWS (Goal Alignment):       ███████░░░░░░ 68.0%          ││
  │  │ WMC (Working Memory):       ████████████░ 91.0%          ││
  │  └─────────────────────────────────────────────────────────┘│
  │                                                             │
  │  System Resources                                           │
  │  ┌─────────────────────────────────────────────────────────┐│
  │  │ RAM:  ████████████░░░░░░░░░░░░ 4.2GB / 8GB (52%)        ││
  │  │ CPU:  ██████░░░░░░░░░░░░░░░░░░ 15%                      ││
  │  │ Disk: ██████████████████░░░░░░░ 12GB / 20GB (60%)       ││
  │  └─────────────────────────────────────────────────────────┘│
  └─────────────────────────────────────────────────────────────┘
</TelemetryHub>
```

### WebSocket Integration
```typescript
// WebSocket for real-time telemetry
const ws = new WebSocket("ws://localhost:8000/ws/telemetry");
ws.onmessage = (event) => {
  const data: TelemetryData = JSON.parse(event.data);
  setMetrics(data);
};
```

---

## Panel 3: Guard Intercept Modal

### Purpose
Security intercept for actions requiring Learning Enablement Proof (LEP).

### Trigger Condition
When the Warden detects `MISSING_LEP` for high-risk actions:
- Shell commands to external hosts
- Network requests to non-allowed domains
- File writes outside workspace

### UI Modal
```tsx
<GuardInterceptModal>
  ┌─────────────────────────────────────────────────────────────┐
  │  ⚠️  KERNEL INTERCEPT: Action Requires Approval             │
  │                                                             │
  │  Action Type: SHELL                                        │
  │  Target: curl -X POST https://api.example.com/data         │
  │  Risk Level: HIGH                                          │
  │                                                             │
  │  [ ] Grant LEP Token (bypass future approvals)             │
  │                                                             │
  │  [ DENY ]                          [ APPROVE ]              │
  └─────────────────────────────────────────────────────────────┘
</GuardInterceptModal>
```

### API Integration
```typescript
// WebSocket for intercept notifications
const ws = new WebSocket("ws://localhost:8000/ws/intercept");
ws.onmessage = (event) => {
  const intercept: InterceptNotification = JSON.parse(event.data);
  setInterceptedAction(intercept);
  setShowModal(true);
};

// Send decision
await fetch("/api/action/respond", {
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({
    action_id: intercept.action_id,
    approve: true,
    lep_token: lepGranted ? "granted" : null,
  }),
});
```

---

## Technology Stack

### Tauri Configuration
```toml
# tauri.conf.json
{
  "tauri": {
    "bundle": {
      "identifier": "com.itheris.sovereign-gateway",
      "icon": ["icons/32x32.png", "icons/128x128.png", "icons/1024x1024.png"]
    },
    "security": {
      "csp": "default-src 'self'; connect-src 'self' ws://localhost:8000"
    }
  }
}
```

### React Component Structure
```
src/
├── components/
│   ├── CommandTerminal.tsx
│   ├── TelemetryHub.tsx
│   └── GuardInterceptModal.tsx
├── hooks/
│   ├── useTelemetry.ts
│   └── useIntercept.ts
├── App.tsx
└── main.tsx
```

---

## Security Considerations

1. **Local-only binding**: API binds to 127.0.0.1 only
2. **No external network**: Frontend cannot access external URLs
3. **CORS restricted**: Only localhost origins allowed
4. **Unix socket permissions**: 0600 mode for sensitive IPC

## Performance Targets

- API response time: < 50ms for socket calls
- WebSocket latency: < 10ms
- Memory footprint: < 50MB for frontend
- CPU usage: < 5% during idle
