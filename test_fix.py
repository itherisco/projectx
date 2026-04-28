#!/usr/bin/env python3
"""Test to verify the UNKNOWN_IDENTITY fix works"""
import zmq
import json
import time

context = zmq.Context()
socket = context.socket(zmq.REQ)
socket.connect('tcp://localhost:5555')
socket.setsockopt(zmq.RCVTIMEO, 5000)
socket.setsockopt(zmq.LINGER, 0)

print("Testing: echo TEST_OK")
msg = {
    'type': 'chat_message',
    'session_id': 'test_session_fix',
    'content': 'echo TEST_OK'
}
socket.send_string(json.dumps(msg))
try:
    reply = socket.recv_string()
    data = json.loads(reply)
    print(f"Response: {data}")
    if 'TEST_OK' in str(data) or data.get('approved') == True:
        print("✅ FIX VERIFIED: Command was approved and executed")
    elif 'blocked' in str(data).lower() or data.get('approved') == False:
        print(f"❌ Command blocked: {data.get('content', 'Unknown reason')}")
    else:
        print(f"? Response: {data}")
except zmq.Again:
    print('❌ Timeout - no response from daemon')
except Exception as e:
    print(f"❌ Error: {e}")
finally:
    socket.close()
    context.term()
