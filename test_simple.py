#!/usr/bin/env python3
import zmq, json
ctx = zmq.Context()
dealer = ctx.socket(zmq.DEALER)
dealer.connect("tcp://127.0.0.1:5555")
msg = {"type": "chat_message", "session_id": "test", "message_id": "t1", "content": "hi"}
dealer.send_string("", zmq.SNDMORE)
dealer.send_string(json.dumps(msg))
dealer.setsockopt(zmq.RCVTIMEO, 3000)
try:
    dealer.recv()
    dealer.recv()
    r = dealer.recv_string()
    with open("/tmp/zmq_result.txt", "w") as f:
        f.write("OK: " + r[:100])
except Exception as e:
    with open("/tmp/zmq_result.txt", "w") as f:
        f.write("FAIL: " + str(e))
ctx.term()