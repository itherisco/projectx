#!/usr/bin/env python3
"""
probe_brain.py - ITHERIS IPC Bridge Validation Probe
Tests bi-directional communication between Sovereign Console and Julia Brain.

Usage: python3 probe_brain.py [--socket-path /run/itheris/itheris.sock] [--event-type network_scan_sim]
"""

import json
import socket
import sys
import os
import time
import argparse

def get_socket_path():
    """Resolve socket path with fallback logic matching Julia's SocketConnector."""
    # Check environment variable first
    env_path = os.environ.get("ITHERIS_SOCKET_PATH")
    if env_path and os.path.exists(env_path):
        return env_path
    
    # Check primary system location
    primary = "/run/itheris/itheris.sock"
    if os.path.exists(primary):
        return primary
    
    # Check home directory fallback
    home = os.path.expanduser("~")
    home_path = f"{home}/.itheris/run/itheris.sock"
    if os.path.exists(home_path):
        return home_path
    
    # Fallback to /tmp
    return "/tmp/itheris.sock"

def send_probe_event(socket_path, event_type="network_scan_sim", target="localhost", status="active"):
    """
    Send a probe event to the Julia Brain via Unix Domain Socket.
    
    Payload format: {"event_type": "...", "target": "...", "status": "..."}
    Expected response: {"action": "...", "confidence": 0.xx}
    """
    # Build probe payload (simulated event)
    payload = {
        "event_type": event_type,
        "target": target,
        "status": status,
        "timestamp": time.time()
    }
    
    # Convert to BrainRequest format expected by Warden
    # The Rust IPC server expects: {"intent": "...", "target": "...", "params": {...}, "requested_by": "..."}
    brain_request = {
        "intent": "user_message",
        "target": "probe_console",
        "params": payload,
        "requested_by": "probe_brain"
    }
    
    start_time = time.time()
    
    try:
        # Connect to Unix Domain Socket
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(10.0)  # 10 second timeout
        
        try:
            sock.connect(socket_path)
        except ConnectionRefusedError:
            print(f"ERROR: Connection refused at {socket_path}", file=sys.stderr)
            return False, None
        except FileNotFoundError:
            print(f"ERROR: Socket file not found: {socket_path}", file=sys.stderr)
            return False, None
        
        # Send JSON payload with newline delimiter
        message = json.dumps(brain_request) + "\n"
        sock.sendall(message.encode('utf-8'))
        
        send_time = time.time()
        
        # Receive response (line-buffered)
        response_data = b""
        sock.settimeout(10.0)
        try:
            # Read until newline
            while b'\n' not in response_data:
                chunk = sock.recv(4096)
                if not chunk:
                    break
                response_data += chunk
            
            # Parse first line only
            response_line = response_data.split(b'\n')[0].decode('utf-8')
            receive_time = time.time()
            
            # Parse JSON response
            response = json.loads(response_line)
            
            # Calculate latency
            latency_ms = (receive_time - send_time) * 1000
            total_latency = (receive_time - start_time) * 1000
            
            # Log with structured output for automated parsing
            print(f"PROBE_SUCCESS: latency_ms={latency_ms:.3f} total_ms={total_latency:.3f}")
            print(f"SEND_TIMESTAMP={send_time:.6f}")
            print(f"RECEIVE_TIMESTAMP={receive_time:.6f}")
            print(f"RESPONSE={json.dumps(response)}")
            
            return True, response
            
        except socket.timeout:
            print("ERROR: Timeout waiting for response (10s)", file=sys.stderr)
            return False, None
        except json.JSONDecodeError as e:
            print(f"ERROR: Invalid JSON response: {e}", file=sys.stderr)
            print(f"RAW: {response_data[:200]}", file=sys.stderr)
            return False, None
        finally:
            sock.close()
            
    except Exception as e:
        print(f"ERROR: Probe failed: {e}", file=sys.stderr)
        return False, None

def validate_response(response):
    """Validate that response contains expected fields for a successful brain response."""
    if not isinstance(response, dict):
        return False, "Response is not a dictionary"
    
    # Check for WardenResponse structure: {"status": "sanctioned|vetoed|error", "result": {...}, "error": "...", ...}
    status = response.get("status", "")
    
    if status == "sanctioned":
        # Success case - check for result object
        result = response.get("result")
        if result is None:
            return False, "Sanctioned response missing 'result' field"
        
        # The result may contain the brain's analysis
        # Expected patterns: {"action": "analyze", "confidence": 0.85} or similar
        if isinstance(result, dict):
            # Accept either direct action/confidence or wrapped in broader result
            if "action" in result or "confidence" in result:
                return True, "Valid brain response with action/confidence"
            else:
                # Still valid if we got a sanctioned result, just not the expected shape
                return True, f"Sanctioned response with keys: {list(result.keys())}"
        else:
            # Scalar result is also acceptable
            return True, "Sanctioned response with scalar result"
    
    elif status == "vetoed":
        return True, "Request vetoed (acceptable response)"
    
    elif status == "error":
        error = response.get("error", "Unknown error")
        return False, f"Warden error: {error}"
    
    else:
        return False, f"Unknown status: {status}"

def main():
    parser = argparse.ArgumentParser(description="ITHERIS IPC Bridge Probe")
    parser.add_argument("--socket-path", help="Path to itheris.sock (overrides env detection)")
    parser.add_argument("--event-type", default="network_scan_sim", 
                       help="Simulated event type (default: network_scan_sim)")
    parser.add_argument("--target", default="localhost",
                       help="Target for the event (default: localhost)")
    parser.add_argument("--status", default="active",
                       help="Event status (default: active)")
    args = parser.parse_args()
    
    # Resolve socket path
    socket_path = args.socket_path or get_socket_path()
    
    print(f"[PROBE] ITHERIS IPC Bridge Validation")
    print(f"[PROBE] Socket: {socket_path}")
    print(f"[PROBE] Event: {args.event_type} -> {args.target}")
    
    # Check socket exists
    if not os.path.exists(socket_path):
        print(f"ERROR: Socket does not exist: {socket_path}", file=sys.stderr)
        print("HINT: Ensure the ITHERIS daemon is running: systemctl status itheris-daemon", file=sys.stderr)
        sys.exit(1)
    
    # Send probe and measure latency
    success, response = send_probe_event(socket_path, args.event_type, args.target, args.status)
    
    if not success:
        print("FAIL: IPC communication failed", file=sys.stderr)
        sys.exit(1)
    
    # Validate response structure
    is_valid, reason = validate_response(response)
    if not is_valid:
        print(f"FAIL: Invalid response: {reason}", file=sys.stderr)
        print(f"Raw response: {json.dumps(response)[:200]}", file=sys.stderr)
        sys.exit(1)
    
    print(f"PASS: Response validated - {reason}")
    sys.exit(0)

if __name__ == "__main__":
    main()
