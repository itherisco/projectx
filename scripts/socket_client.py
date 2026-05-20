#!/usr/bin/env python3
"""
Socket Client Helper for ITHERIS IPC Health Checks
Replaces nc -U for systems where netcat doesn't support Unix sockets
"""

import socket
import sys
import json
import time
import argparse


def send_message(socket_path: str, message: str, timeout: float = 2.0) -> str:
    """
    Send a message to a Unix domain socket and return the response.
    
    Args:
        socket_path: Path to the Unix domain socket
        message: Message to send (will be encoded as UTF-8)
        timeout: Socket timeout in seconds
    
    Returns:
        Response string from the server
    """
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(timeout)
    
    try:
        sock.connect(socket_path)
        # Add newline for newline-delimited JSON protocol
        if not message.endswith('\n'):
            message += '\n'
        sock.sendall(message.encode('utf-8'))
        
        # Receive response
        response_parts = []
        while True:
            try:
                chunk = sock.recv(4096)
                if not chunk:
                    break
                response_parts.append(chunk.decode('utf-8'))
            except socket.timeout:
                break
        
        return ''.join(response_parts)
    finally:
        sock.close()


def latency_test(socket_path: str, message: str = '{"action": "LOG", "payload": "ping"}') -> float:
    """
    Measure latency for a socket request in milliseconds.
    Uses default socket path if none provided.
    """
    """
    Measure latency for a socket request in milliseconds.
    
    Returns:
        Latency in milliseconds
    """
    start = time.perf_counter()
    try:
        send_message(socket_path, message, timeout=1.0)
    except Exception:
        pass  # Ignore errors for latency measurement
    end = time.perf_counter()
    return (end - start) * 1000  # Convert to ms


def concurrent_test(socket_path: str, count: int = 5) -> int:
    """
    Test concurrent connections to the socket.
    
    Returns:
        Number of successful connections
    """
    import concurrent.futures
    
    def single_ping():
        try:
            send_message(socket_path, '{"action": "LOG", "payload": "ping"}', timeout=1.0)
            return True
        except Exception:
            return False
    
    with concurrent.futures.ThreadPoolExecutor(max_workers=count) as executor:
        futures = [executor.submit(single_ping) for _ in range(count)]
        results = [f.result() for f in concurrent.futures.as_completed(futures)]
    
    return sum(1 for r in results if r)


def main():
    parser = argparse.ArgumentParser(description='Socket client for ITHERIS IPC')
    parser.add_argument('socket_path', help='Path to Unix domain socket')
    parser.add_argument('--message', '-m', help='Message to send')
    parser.add_argument('--file', '-f', help='Read message from file')
    parser.add_argument('--latency', '-l', action='store_true', help='Measure latency')
    parser.add_argument('--concurrent', '-c', type=int, metavar='N', 
                        help='Run N concurrent connections')
    parser.add_argument('--timeout', '-t', type=float, default=2.0,
                        help='Socket timeout in seconds (default: 2.0)')
    parser.add_argument('--quiet', '-q', action='store_true',
                        help='Only output response, no errors')
    
    args = parser.parse_args()
    
    # Determine message
    message = args.message
    if args.file:
        with open(args.file, 'r') as f:
            message = f.read()
    if not message:
        # Read from stdin if no message provided
        message = sys.stdin.read()
    
    try:
        if args.latency:
            latency = latency_test(args.socket_path, message)
            print(f"{latency:.2f}")
            sys.exit(0)
        elif args.concurrent:
            success_count = concurrent_test(args.socket_path, args.concurrent)
            print(f"{success_count}")
            sys.exit(0)
        else:
            response = send_message(args.socket_path, message, args.timeout)
            print(response, end='')
            sys.exit(0)
    except Exception as e:
        if not args.quiet:
            print(f"Error: {e}", file=sys.stderr)
        sys.exit(1)


if __name__ == '__main__':
    main()
