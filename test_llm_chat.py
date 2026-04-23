#!/usr/bin/env python3
"""
Test script for Itheris LLM Chat Integration
Tests the ZMQ chat interface with LLM responses
"""

import zmq
import json
import uuid
import time
import sys

CHAT_PORT = 5555

def test_chat():
    """Test chat interface with LLM integration"""
    
    print("=" * 60)
    print("ITHERIS LLM Chat Integration Test")
    print("=" * 60)
    
    # Create ZMQ context and socket
    ctx = zmq.Context()
    socket = ctx.socket(zmq.REQ)
    socket.connect(f"tcp://localhost:{CHAT_PORT}")
    socket.setsockopt(zmq.RCVTIMEO, 10000)  # 10 second timeout
    
    session_id = str(uuid.uuid4())[:8]
    
    test_messages = [
        "Hello! Who are you?",
        "What can you help me with?",
        "What's the weather like today?",
    ]
    
    print(f"\nSession ID: {session_id}")
    print(f"Testing {len(test_messages)} messages...\n")
    
    for i, message in enumerate(test_messages, 1):
        print(f"[{i}/{len(test_messages)}] User: {message}")
        
        # Send message
        payload = json.dumps({
            "type": "chat_message",
            "session_id": session_id,
            "message_id": str(uuid.uuid4())[:12],
            "content": message,
        })
        
        try:
            socket.send_string(payload)
            
            # Receive response
            response_raw = socket.recv_string()
            response = json.loads(response_raw)
            
            content = response.get("content", "No response")
            has_llm = response.get("has_llm", False)
            
            print(f"       Itheris: {content[:100]}{'...' if len(content) > 100 else ''}")
            print(f"       [LLM: {'✓' if has_llm else '✗'}]")
            print()
            
        except zmq.error.Again:
            print(f"       ✗ Timeout - no response from daemon")
            return False
        except Exception as e:
            print(f"       ✗ Error: {e}")
            return False
    
    socket.close()
    ctx.term()
    
    print("=" * 60)
    print("Test completed successfully!")
    print("=" * 60)
    return True

if __name__ == "__main__":
    success = test_chat()
    sys.exit(0 if success else 1)
