#!/usr/bin/env python3
import socket
import os

def test_socket():
    socket_path = '/run/itheris/itheris.sock'
    print(f"Testing socket: {socket_path}")
    print(f"Socket exists: {os.path.exists(socket_path)}")
    print(f"Socket is a socket: {os.path.issocket(socket_path) if hasattr(os, 'issocket') else 'unknown'}")
    
    if os.path.exists(socket_path):
        try:
            sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            print("Socket created")
            sock.settimeout(5.0)
            print("Connecting...")
            sock.connect(socket_path)
            print("Connected!")
            
            # Send test data
            test_data = b'{"test": "data"}\n'
            print(f"Sending: {test_data}")
            sock.send(test_data)
            
            # Try to receive
            response = sock.recv(1024)
            print(f"Received: {response}")
            
            sock.close()
            print("Socket closed successfully")
            return True
        except Exception as e:
            print(f"Error: {e}")
            try:
                sock.close()
            except:
                pass
            return False
    else:
        print("Socket does not exist")
        return False

if __name__ == "__main__":
    test_socket()
