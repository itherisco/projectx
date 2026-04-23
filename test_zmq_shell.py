#!/usr/bin/env python3
import zmq
import json

context = zmq.Context()
socket = context.socket(zmq.REQ)
socket.connect('tcp://localhost:5555')
socket.setsockopt(zmq.RCVTIMEO, 5000)

# Test allowed commands with proper JSON format
test_commands = [
    ('echo TEST_OK', 'test_session_1'),
    ('pwd', 'test_session_2'),
    ('date', 'test_session_3'),
    ('whoami', 'test_session_4'),
    ('ls -la /tmp', 'test_session_5'),
    ('uname -a', 'test_session_6')
]

print("="*60)
print("ZMQ Shell Command Test - Kernel Approval")
print("="*60)

for cmd, session in test_commands:
    print(f'\n>>> Testing: {cmd}')
    msg = {
        'type': 'chat_message',
        'session_id': session,
        'content': cmd
    }
    socket.send_string(json.dumps(msg))
    try:
        reply = socket.recv_string()
        data = json.loads(reply)
        status = "✅ APPROVED" if data.get('approved') else "❌ DENIED"
        print(f'<<< {status}: {data.get("reason", "No reason")[:80]}')
    except zmq.Again:
        print('<<< Timeout (no response)')
    except json.JSONDecodeError:
        print(f'<<< Raw: {reply[:100]}')

socket.close()
context.term()
print("\n" + "="*60)
print("Test complete")
