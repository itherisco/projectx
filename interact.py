#!/usr/bin/env python3
"""
ITHERIS CLI Client - Interact with the autonomous AI system
"""
import socket
import json
import sys
import os

# Socket path following Option A multiplexed architecture
# Default derived from ITHERIS_SOCKET_PATH for consistency with Rust daemon and cli_client.py
from pathlib import Path
SOCKET_BASE = os.path.dirname(os.environ.get("ITHERIS_SOCKET_PATH", "/run/itheris/itheris.sock"))
if not SOCKET_BASE or not os.path.isdir(SOCKET_BASE):
    SOCKET_BASE = os.path.join(str(Path.home()), ".itheris", "run")
ACTION_SOCKET = os.environ.get("ITHERIS_ACTION_SOCKET", os.path.join(SOCKET_BASE, "itheris_actions.sock"))
DAEMON_SOCKET = os.path.join(SOCKET_BASE, "itheris.sock")

def query_system():
    """Query system status via HTTP API"""
    import urllib.request
    try:
        req = urllib.request.Request('http://localhost:8080/api/status')
        with urllib.request.urlopen(req, timeout=3) as resp:
            return json.loads(resp.read().decode())
    except Exception as e:
        return {"error": str(e)}

def send_action(action_type, payload, speak=False):
    """Send action to the kernel via Unix socket using BrainRequest format"""
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(10)
    try:
        sock.connect(ACTION_SOCKET)
        # Use BrainRequest format matching ipc_server.rs with LEP parameters
        msg = json.dumps({
            "intent": action_type,
            "target": payload.get("target", "") if isinstance(payload, dict) else str(payload),
            "params": payload,
            "requested_by": "test_user",  # Valid identity in kernel allowlist (julia_brain, JuliaBrain_Bridge, JuliaBrain_Socket, test_user)
            "priority": 1.0,
            "reward": 0.8,
            "risk": 0.0
        })
        sock.sendall(msg.encode() + b'\n')
        
        # Wait for response
        data = b''
        while True:
            try:
                chunk = sock.recv(4096)
                if not chunk:
                    break
                data += chunk
            except socket.timeout:
                break
        return data.decode() if data else None
    except Exception as e:
        return f"Error: {e}"
    finally:
        sock.close()

if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("ITHERIS CLI Client")
        print("Usage: python3 interact.py <command> [args...]")
        print("")
        print("Commands:")
        print("  status        - Get system health and status")
        print("  capabilities  - List available capabilities")
        print("  stats         - Get kernel statistics")
        print("  info          - Get system information")
        print("  health        - Detailed health check")
        sys.exit(1)
    
    cmd = sys.argv[1].lower()
    
    if cmd == "status":
        result = query_system()
        print(json.dumps(result, indent=2))
    elif cmd == "capabilities":
        import urllib.request
        req = urllib.request.Request('http://localhost:8080/api/capabilities')
        with urllib.request.urlopen(req, timeout=3) as resp:
            print(json.dumps(json.loads(resp.read().decode()), indent=2))
    elif cmd == "stats":
        import urllib.request
        req = urllib.request.Request('http://localhost:8080/api/stats')
        with urllib.request.urlopen(req, timeout=3) as resp:
            print(json.dumps(json.loads(resp.read().decode()), indent=2))
    elif cmd == "info":
        import urllib.request
        req = urllib.request.Request('http://localhost:8080/api/info')
        with urllib.request.urlopen(req, timeout=3) as resp:
            print(json.dumps(json.loads(resp.read().decode()), indent=2))
    elif cmd == "health":
        import urllib.request
        req = urllib.request.Request('http://localhost:8080/health')
        with urllib.request.urlopen(req, timeout=3) as resp:
            print(json.dumps(json.loads(resp.read().decode()), indent=2))
    elif cmd == "actions":
        import urllib.request
        req = urllib.request.Request('http://localhost:8080/api/actions?limit=10')
        with urllib.request.urlopen(req, timeout=3) as resp:
            print(json.dumps(json.loads(resp.read().decode()), indent=2))
    else:
        print(f"Unknown command: {cmd}")
        sys.exit(1)