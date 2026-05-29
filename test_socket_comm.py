#!/usr/bin/env python3
"""
Test Socket Communication - Itheris Brain IPC
Uses BrainRequest format: {"intent": "string", "target": "string", "params": object, "requested_by": "string"}
"""
import socket
import json
import time
from pathlib import Path

# Socket paths (both point to the same IPC server running in the daemon)
ACTION_SOCKET = Path.home() / ".itheris" / "run" / "itheris_actions.sock"
MAIN_SOCKET = Path.home() / ".itheris" / "run" / "itheris.sock"

def send_receive_action(intent: str, target: str, params=None):
    """Send a BrainRequest and receive response on the same socket connection."""
    print(f"Testing: {intent} -> {target}")
    
    # Create BrainRequest matching ipc_server.rs BrainRequest struct
    request = {
        "intent": intent,
        "target": target,
        "params": params,
        "requested_by": "JuliaBrain_Socket"  # Must match kernel allowlist
    }
    
    request_json = json.dumps(request) + "\n"
    print(f"Sending: {request_json.strip()}")
    
    sock = None
    try:
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(5.0)
        sock.connect(str(ACTION_SOCKET))
        sock.send(request_json.encode('utf-8'))
        
        response_data = sock.recv(65536)
        
        if response_data:
            response_str = response_data.decode('utf-8').strip()
            print(f"Received: {response_str}")
            try:
                response_json = json.loads(response_str)
                print(f"Parsed: {json.dumps(response_json, indent=2)}")
                return response_json
            except json.JSONDecodeError:
                print(f"Raw response (not JSON): {response_str}")
                return {"raw": response_str}
        else:
            print("ERROR: No response received")
            return None
            
    except Exception as e:
        print(f"ERROR: {e}")
        return None
    finally:
        if sock is not None:
            try:
                sock.close()
            except Exception:
                pass

print("=" * 60)
print("Socket Communication Test")
print("=" * 60)

# Test 1: Execute pwd
result1 = send_receive_action("execute", "pwd")
print()

# Test 2: Execute ls -la  
result2 = send_receive_action("execute", "ls -la")
print()

# Test 3: Heartbeat
result3 = send_receive_action("heartbeat", "ping")
print()

# Test 4: SQLite probe
result4 = send_receive_action("read_file", "sqlite_probe")
print()

print("=" * 60)
print("Test Complete")
print("=" * 60)
