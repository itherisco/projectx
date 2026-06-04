#!/usr/bin/env python3
"""
validate_brain_direct.py - Direct IPC validation for ITHERIS Brain
Tests the Unix socket connection and dream cycle trigger with minimal dependencies.
"""

import json
import socket
import sys
import time

# Socket paths derived from project structure
SOCKET_PATH = "/run/itheris/itheris_actions.sock"
FALLBACK_PATH = "/home/badra/.itheris/run/itheris_actions.sock"

def find_socket():
    """Find the available IPC socket."""
    for path in [SOCKET_PATH, FALLBACK_PATH]:
        try:
            with open(path, 'rb') as f:
                return path
        except FileNotFoundError:
            continue
    return None

def test_heartbeat(socket_path):
    """Test basic IPC connectivity with heartbeat."""
    try:
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(3.0)
        sock.connect(socket_path)
        
        msg = {"intent": "heartbeat", "target": "warden", "params": {"energy": 1.0}}
        sock.sendall((json.dumps(msg) + "\n").encode())
        
        data = sock.recv(65536)
        sock.close()
        
        response = json.loads(data.decode())
        if response.get("status") == "sanctioned":
            print(f"[PASS] Heartbeat acknowledged: {response}")
            return True
        else:
            print(f"[WARN] Heartbeat response: {response}")
            return False
    except Exception as e:
        print(f"[FAIL] Heartbeat error: {e}")
        return False

def test_dream_cycle(socket_path):
    """Test dream cycle trigger via IPC."""
    try:
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(10.0)
        sock.connect(socket_path)
        
        msg = {
            "intent": "execute_capability",
            "target": "trigger_dream_cycle",
            "params": {
                "command": "trigger_dream_cycle",
                "batch_size": 10,
                "benchmark_mode": True
            }
        }
        sock.sendall((json.dumps(msg) + "\n").encode())
        
        data = sock.recv(65536)
        sock.close()
        
        response = json.loads(data.decode())
        status = response.get("status", "unknown")
        print(f"[INFO] Dream cycle response: status={status}")
        
        if status == "sanctioned":
            print(f"[PASS] Dream cycle executed: {response.get('result', {})}")
            return True
        else:
            # In standalone mode without Julia brain, veto is expected
            print(f"[INFO] Response: {response.get('error', 'no error')}")
            return False
    except Exception as e:
        print(f"[FAIL] Dream cycle error: {e}")
        return False

def main():
    socket_path = find_socket()
    if not socket_path:
        print("ERROR: No IPC socket found")
        print("Available paths checked:")
        for p in [SOCKET_PATH, FALLBACK_PATH]:
            print(f"  - {p}")
        sys.exit(1)
    
    print(f"[INFO] Found socket at: {socket_path}")
    
    # Phase 1: Basic connectivity
    print("\n[PHASE 1] Testing IPC connectivity...")
    if not test_heartbeat(socket_path):
        print("IPC connectivity test failed")
    
    # Phase 2: Dream cycle
    print("\n[PHASE 2] Testing dream cycle trigger...")
    test_dream_cycle(socket_path)
    
    print("\n[DONE] Validation sequence complete")

if __name__ == "__main__":
    main()