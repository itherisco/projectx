#!/usr/bin/env python3
import zmq
import json
import uuid
import time

def test_launch():
    ctx = zmq.Context()
    dealer = ctx.socket(zmq.REQ)
    dealer.connect("tcp://localhost:5555")
    
    session = str(uuid.uuid4())[:8]
    msg_id = str(uuid.uuid4())[:12]
    
    payload = json.dumps({
        "type": "chat_message",
        "session_id": session,
        "message_id": msg_id,
        "content": "Launch xterm",
    })
    
    print("Sending launch command...")
    dealer.send_string(payload)
    
    # Wait for response
    poller = zmq.Poller()
    poller.register(dealer, zmq.POLLIN)
    if dict(poller.poll(timeout=5000)):
        raw = dealer.recv_string()
        data = json.loads(raw)
        print(f"Response: {data}")
    else:
        print("Timeout waiting for response")
    
    dealer.close()
    ctx.term()

if __name__ == "__main__":
    test_launch()