#!/usr/bin/env python3
"""
Test Shell Action via Action Listener Socket
Uses StrictActionPayload format: {"action": "SHELL", "payload": "echo TEST", "requested_by": "JuliaBrain_Socket"}
"""
import socket
import json

ACTION_SOCKET = "/home/badra/.itheris/run/itheris_actions.sock"

def send_shell_action(command: str, requested_by: str = "JuliaBrain_Socket"):
    """Send a SHELL action using StrictActionPayload format."""
    print(f"Sending SHELL action: {command} (as {requested_by})")
    
    request = {
        "action": "SHELL",
        "payload": command,
        "requested_by": requested_by
    }
    
    request_json = json.dumps(request) + "\n"
    print(f"Sending: {request_json.strip()}")
    
    try:
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(5.0)
        sock.connect(ACTION_SOCKET)
        sock.send(request_json.encode('utf-8'))
        
        response_data = sock.recv(65536)
        sock.close()
        
        if response_data:
            response_str = response_data.decode('utf-8').strip()
            print(f"Received: {response_str}")
            try:
                response_json = json.loads(response_str)
                print(f"Parsed: {json.dumps(response_json, indent=2)}")
                return response_json
            except json.JSONDecodeError:
                print(f"Raw response: {response_str}")
                return {"raw": response_str}
        else:
            print("ERROR: No response received")
            return None
            
    except Exception as e:
        print(f"ERROR: {e}")
        return None

print("=" * 60)
print("Shell Action Test - StrictActionPayload Format")
print("=" * 60)

# Test: echo TEST command
result = send_shell_action("echo TEST")

print()
print("=" * 60)
print("Test Complete")
print("=" * 60)