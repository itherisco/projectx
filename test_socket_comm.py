#!/usr/bin/env python3
import socket
import json
import time

ACTION_SOCKET = "/home/badra/.itheris/run/itheris_actions.sock"
FEEDBACK_SOCKET = "/home/badra/.itheris/run/itheris.sock"

def send_receive_action(action_type, payload, speak=False):
    print(f"Testing: {action_type} -> {payload}")
    
    # Create strict action payload matching StrictActionPayload schema
    request = {
        "action": action_type,
        "payload": payload,
        "speak": speak
    }
    
    request_json = json.dumps(request) + "\n"
    print(f"Sending: {request_json.strip()}")
    
    try:
        # Send to action socket
        action_sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        action_sock.connect(ACTION_SOCKET)
        action_sock.send(request_json.encode('utf-8'))
        action_sock.close()
        
        # Listen for response on feedback socket
        feedback_sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        feedback_sock.settimeout(5.0)  # 5 second timeout
        feedback_sock.connect(FEEDBACK_SOCKET)
        
        response_data = b""
        start_time = time.time()
        while time.time() - start_time < 5.0:
            try:
                chunk = feedback_sock.recv(4096)
                if not chunk:
                    break
                response_data += chunk
                if b'\n' in chunk:  # Assuming response ends with newline
                    break
            except socket.timeout:
                break
        
        feedback_sock.close()
        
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

print("=" * 60)
print("Socket Communication Test")
print("=" * 60)

# Test 1: SHELL action with pwd
result1 = send_receive_action("SHELL", "pwd")
print()

# Test 2: SHELL action with ls
result2 = send_receive_action("SHELL", "ls -la")
print()

# Test 3: SHELL action with echo
result3 = send_receive_action("SHELL", "echo 'Hello ITHERIS'")
print()

print("=" * 60)
print("Test Complete")
print("=" * 60)