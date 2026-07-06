import socket
import time
import json
import statistics
import sys

import os
SOCKET_PATH = os.environ.get("ITHERIS_SOCKET_PATH", "/run/itheris/itheris_bridge.sock")

def send_heartbeat(seq):
    msg = {
        "intent": "heartbeat",
        "target": "warden",
        "params": {
            "energy": 1.0,
            "cycle": seq
        }
    }
    try:
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(5.0)  # 5 second timeout
        sock.connect(SOCKET_PATH)
        sock.sendall(json.dumps(msg).encode('utf-8') + b'\n')
        data = sock.recv(65536)
        sock.close()
        return json.loads(data.decode('utf-8'))
    except Exception as e:
        return {"error": str(e)}

def main():
    num_messages = 1000
    latencies = []
    errors = 0
    start_time = time.time()
    
    print(f"Sending {num_messages} heartbeat messages to {SOCKET_PATH}")
    
    for i in range(num_messages):
        msg_start = time.time()
        response = send_heartbeat(i)
        msg_end = time.time()
        
        if "error" in response:
            errors += 1
            print(f"Error on message {i}: {response['error']}")
        else:
            latency = (msg_end - msg_start) * 1000  # ms
            latencies.append(latency)
            
        if i % 100 == 0:
            print(f"Sent {i} messages...")
    
    end_time = time.time()
    total_time = end_time - start_time
    
    print("\n=== Results ===")
    print(f"Total time: {total_time:.2f} seconds")
    print(f"Messages sent: {num_messages}")
    print(f"Errors: {errors}")
    print(f"Success rate: {(num_messages - errors) / num_messages * 100:.2f}%")
    
    if latencies:
        print(f"Latency (ms):")
        print(f"  Min: {min(latencies):.2f}")
        print(f"  Max: {max(latencies):.2f}")
        print(f"  Mean: {statistics.mean(latencies):.2f}")
        print(f"  Median: {statistics.median(latencies):.2f}")
        print(f"  95th percentile: {statistics.quantiles(latencies, n=20)[18]:.2f}")
        print(f"  99th percentile: {statistics.quantiles(latencies, n=100)[98]:.2f}")
    
    print(f"Actual rate: {num_messages / total_time:.2f} messages/second")

if __name__ == "__main__":
    main()
