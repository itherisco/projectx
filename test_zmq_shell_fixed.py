#!/usr/bin/env python3
import zmq
import json

def test_command(cmd, session):
    """Test a single command with fresh socket"""
    context = zmq.Context()
    socket = context.socket(zmq.REQ)
    socket.connect('tcp://localhost:5557')  # Rust daemon ZMQ chat port (Julia uses 5555/5556)
    socket.setsockopt(zmq.RCVTIMEO, 5000)
    socket.setsockopt(zmq.LINGER, 0)
    
    msg = {
        'type': 'chat_message',
        'session_id': session,
        'content': cmd
    }
    
    try:
        socket.send_string(json.dumps(msg))
        reply = socket.recv_string()
        data = json.loads(reply)
        return data
    except zmq.Again:
        return {'approved': False, 'reason': 'Timeout', 'error': 'timeout'}
    except json.JSONDecodeError:
        return {'approved': False, 'reason': reply, 'error': 'json'}
    except Exception as e:
        return {'approved': False, 'reason': str(e), 'error': 'exception'}
    finally:
        socket.close()
        context.term()

# Test allowed commands
test_commands = [
    'echo TEST_OK',
    'pwd',
    'date',
    'whoami',
    'ls -la /tmp',
    'uname -a'
]

print("="*70)
print("ZMQ Shell Command Test - Kernel Approval")
print("="*70)

for i, cmd in enumerate(test_commands):
    print(f'\n>>> Testing: {cmd}')
    result = test_command(cmd, f'test_session_{i}')
    
    if result.get('error') == 'timeout':
        print(f'<<< ⏱️  Timeout (kernel may be processing or ZMQ not ready)')
    elif result.get('approved'):
        reason = result.get('reason', 'No reason')
        if len(reason) > 60:
            reason = reason[:57] + '...'
        print(f'<<< ✅ APPROVED: {reason}')
    else:
        reason = result.get('reason', 'No reason')
        if len(reason) > 60:
            reason = reason[:57] + '...'
        print(f'<<< ❌ DENIED: {reason}')

print("\n" + "="*70)
print("Test complete")
