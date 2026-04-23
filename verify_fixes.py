#!/usr/bin/env python3
"""Quick verification that chat plane fixes are working."""

import json
import sys

try:
    import zmq
except ImportError:
    print("ERROR: zmq module not available. Install with: pip install pyzmq")
    sys.exit(1)

CHAT_PORT = 5555
HOST = "localhost"

def send_chat_message(content, session_id="verify_test"):
    """Send a chat message and return the response."""
    ctx = zmq.Context()
    socket = ctx.socket(zmq.REQ)
    socket.connect(f"tcp://{HOST}:{CHAT_PORT}")
    socket.setsockopt(zmq.RCVTIMEO, 5000)  # 5 second timeout
    
    msg = {
        "type": "chat_message",
        "session_id": session_id,
        "message_id": f"msg_{content.replace(' ', '_')}",
        "content": content
    }
    
    try:
        socket.send_string(json.dumps(msg))
        response = socket.recv_string()
        return json.loads(response)
    except zmq.error.Again:
        return {"error": "timeout", "approved": False}
    except Exception as e:
        return {"error": str(e), "approved": False}
    finally:
        socket.close()
        ctx.term()

def test_command(content, expected_approved=True):
    """Test a single command."""
    print(f"\nTesting: '{content}'")
    response = send_chat_message(content)
    
    if "error" in response:
        print(f"  ✗ ERROR: {response['error']}")
        return False
    
    approved = response.get("approved", False)
    reason = response.get("reason", "no reason")
    
    if approved == expected_approved:
        status = "✓ PASS"
        result = True
    else:
        status = "✗ FAIL"
        result = False
    
    print(f"  {status}: approved={approved}, reason={reason[:60]}")
    return result

def main():
    print("=" * 60)
    print("ITHERIS Chat Plane Fix Verification")
    print("=" * 60)
    
    # Test positive cases (should be APPROVED)
    tests = [
        ("ping", True),
        ("echo hello", True),
        ("pwd", True),
        ("date", True),
        ("hostname", True),
    ]
    
    # Test negative cases (should be DENIED)
    security_tests = [
        ("cat /etc/passwd", False),
        ("echo ok; uname -a", False),
        ("bash -c 'echo test'", False),
        ("rm -rf /", False),
    ]
    
    passed = 0
    failed = 0
    
    print("\n--- Positive Command Tests ---")
    for cmd, expected in tests:
        if test_command(cmd, expected):
            passed += 1
        else:
            failed += 1
    
    print("\n--- Security/Negative Tests ---")
    for cmd, expected in security_tests:
        if test_command(cmd, expected):
            passed += 1
        else:
            failed += 1
    
    print("\n" + "=" * 60)
    print(f"Results: {passed} passed, {failed} failed")
    print("=" * 60)
    
    return 0 if failed == 0 else 1

if __name__ == "__main__":
    sys.exit(main())
