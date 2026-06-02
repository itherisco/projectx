#!/usr/bin/env python3
"""
probe_brain_zmq.py - ITHERIS ZMQ Bridge Validation Probe
Tests bi-directional communication with the Julia Brain via ZMQ chat interface.

Uses ZMQ DEALER socket to connect to the ZMQBridge DEALER endpoint.
Requires: pip install pyzmq
"""

import zmq
import json
import sys
import time
import argparse
import uuid
import os

# Default ports match ZMQBridge.jl defaults (5555/5556) and GUI defaults (5557/5558)
ZMQ_CHAT_PORT = int(os.environ.get("ITHERIS_ZMQ_CHAT_PORT", "5555"))
ZMQ_METRICS_PORT = int(os.environ.get("ITHERIS_ZMQ_METRICS_PORT", "5556"))

def send_chat_probe(host="127.0.0.1", port=ZMQ_CHAT_PORT, message="Hello from probe"):
    """
    Send a chat message to the ZMQBridge and wait for response.
    
    Protocol: JSON with fields type, session_id, message_id, content.
    Returns: dict with status, response_content, latency_ms
    """
    ctx = zmq.Context()
    socket = ctx.socket(zmq.DEALER)
    socket.setsockopt(zmq.RCVTIMEO, 10000)  # 10s timeout
    socket.setsockopt(zmq.SNDTIMEO, 5000)   # 5s send timeout
    socket.setsockopt(zmq.CONFLATE, 1)      # Only keep latest message
    socket.setsockopt(zmq.IDENTITY, f"probe_{uuid.uuid4().hex[:8]}".encode())
    
    addr = f"tcp://{host}:{port}"
    try:
        socket.connect(addr)
    except Exception as e:
        print(f"ERROR: Cannot connect to {addr}: {e}", file=sys.stderr)
        return False, None
    
    # Build chat message
    session_id = "probe_session"
    message_id = f"msg_{int(time.time()*1000)}"
    payload = {
        "type": "chat_message",
        "session_id": session_id,
        "message_id": message_id,
        "content": message,
        "timestamp": time.time()
    }
    
    time.sleep(0.1)  # Brief wait for connection
    
    start = time.time()
    try:
        # Send using send_string like the GUI does
        socket.send_json(payload)
        
        # Poll for response
        poller = zmq.Poller()
        poller.register(socket, zmq.POLLIN)
        
        socks = dict(poller.poll(10000))
        if socket in socks and socks[socket] == zmq.POLLIN:
            response = socket.recv_json()
            latency = (time.time() - start) * 1000
            print(f"PROBE_SUCCESS: latency_ms={latency:.3f}")
            print(f"RESPONSE={json.dumps(response)}")
            return True, response
        else:
            print("ERROR: No response ready (polling timeout)", file=sys.stderr)
            return False, None
    except zmq.Again:
        print("ERROR: Timeout waiting for ZMQ response", file=sys.stderr)
        return False, None
    except Exception as e:
        print(f"ERROR: ZMQ communication failed: {e}", file=sys.stderr)
        import traceback
        traceback.print_exc()
        return False, None
    finally:
        socket.close()
        ctx.term()

def validate_response(resp):
    """Validate response contains expected fields."""
    if not isinstance(resp, dict):
        return False, "Response not a dict"
    if resp.get("type") != "response":
        return False, f"Expected type=response, got {resp.get('type')}"
    content = resp.get("content", "")
    if not isinstance(content, str):
        return False, "Missing or invalid content field"
    # Success condition: response includes some content (could be from LLM or kernel)
    return True, f"Valid response with content length {len(content)}"

def main():
    parser = argparse.ArgumentParser(description="ITHERIS ZMQ Bridge Probe")
    parser.add_argument("--host", default="127.0.0.1", help="ZMQ host (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=5555, help="ZMQ chat port (default: 5555)")
    parser.add_argument("--message", default="Hello ITHERIS", help="Message content to send")
    args = parser.parse_args()
    
    print(f"[PROBE] Connecting to ZMQ chat at {args.host}:{args.port}")
    print(f"[PROBE] Sending: {args.message}")
    
    success, resp = send_chat_probe(args.host, args.port, args.message)
    if not success:
        print("FAIL: No response received", file=sys.stderr)
        sys.exit(1)
    
    valid, reason = validate_response(resp)
    if not valid:
        print(f"FAIL: Invalid response: {reason}", file=sys.stderr)
        sys.exit(1)
    
    print(f"PASS: {reason}")
    sys.exit(0)

if __name__ == "__main__":
    main()
