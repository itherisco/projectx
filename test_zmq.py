#!/usr/bin/env python3
"""Test script for ITHERIS ZMQ Bridge connectivity"""
import zmq, json, sys

def test_connection():
    ctx = zmq.Context()
    dealer = ctx.socket(zmq.DEALER)
    dealer.connect("tcp://127.0.0.1:5555")
    
    msg = {
        "type": "chat_message",
        "session_id": "test_gui",
        "message_id": "msg001",
        "content": "hello"
    }
    
    dealer.send_string("", zmq.SNDMORE)
    dealer.send_string(json.dumps(msg))
    
    # Set timeout
    dealer.setsockopt(zmq.RCVTIMEO, 5000)
    
    try:
        identity = dealer.recv()
        delim = dealer.recv()
        response = dealer.recv_string()
        print("SUCCESS: Response received")
        print("Response:", response[:200] if len(response) > 200 else response)
        return True
    except zmq.Again:
        print("TIMEOUT: No response within 5 seconds")
        return False
    finally:
        ctx.term()

if __name__ == "__main__":
    success = test_connection()
    sys.exit(0 if success else 1)