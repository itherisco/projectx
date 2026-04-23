import zmq
import json
import sys

context = zmq.Context()
socket = context.socket(zmq.REQ)
socket.connect("ipc:///run/itheris/itheris.sock")

while True:
    user_text = input("Itheris > ")
    socket.send(json.dumps({"intent": "user_input", "content": user_text}).encode('utf-8'))
    try:
        response = socket.recv().decode('utf-8')
        response_json = json.loads(response)
        print(response_json['content'])
    except zmq.error.ZMQError:
        print("\n[!] Warden is offline. Ensure the Rust core is running.")
        break
