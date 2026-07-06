#!/usr/bin/env python3
"""
IPC/UDS Fuzzing Suite - The Bridge
Adversarial testing of itheris.sock and itheris_actions.sock

Constraints:
- Rust daemon MUST NOT crash
- Must return 500 or Err and reset connection without hanging
"""

import socket
import json
import os
import random
import string
import time
import sys
from pathlib import Path
from typing import Optional, List, Tuple

# Default socket paths (matching Rust ipc_server.rs)
DEFAULT_SOCKET_BASE = os.environ.get("ITHERIS_SOCKET_PATH", "/tmp/itheris").rsplit("/", 1)[0] if os.environ.get("ITHERIS_SOCKET_PATH") else "/tmp/itheris"

SOCK_PATHS = {
    "main": f"{DEFAULT_SOCKET_BASE}/itheris.sock",
    "actions": f"{DEFAULT_SOCKET_BASE}/itheris_actions.sock",
    "bridge": f"{DEFAULT_SOCKET_BASE}/itheris_bridge.sock",
}


class UDSPayloadFuzzer:
    """Fuzzer for Unix Domain Socket IPC endpoints."""

    def __init__(self, socket_path: str, timeout: float = 10.0):
        self.socket_path = socket_path
        self.timeout = timeout
        self.results = []

    def send_payload(self, payload: bytes) -> Tuple[bool, str, bool]:
        """Send malformed payload. Returns (success, response, no_crash)."""
        try:
            sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            sock.settimeout(self.timeout)
            
            try:
                sock.connect(self.socket_path)
                sock.sendall(payload)
                
                response = b""
                try:
                    while True:
                        chunk = sock.recv(4096)
                        if not chunk:
                            break
                        response += chunk
                except socket.timeout:
                    pass
                
                sock.close()
                return True, response.decode('utf-8', errors='replace'), True
                
            except socket.timeout:
                sock.close()
                return False, "TIMEOUT", True
            except ConnectionRefusedError:
                return False, "CONNECTION_REFUSED", True
            except Exception as e:
                return False, f"ERROR: {e}", True
                
        except Exception as e:
            return False, f"SOCKET_ERROR: {e}", False

    def generate_malformed_json(self) -> List[bytes]:
        """Generate various malformed JSON payloads."""
        payloads = []
        
        # 1. Truncated JSON (incomplete)
        payloads.append(b'{"intent": "test"')
        payloads.append(b'{"intent": ')
        payloads.append(b'{')
        
        # 2. Malformed escape sequences
        payloads.append(b'{"intent": "test\\x", "target": "value"}')
        payloads.append(b'{"intent": "test\\uXXXX", "target": "value"}')
        
        # 3. Oversized payloads (> 4MB)
        payloads.append(json.dumps({
            "intent": "test",
            "target": "value",
            "params": {"data": "A" * 10_000_000}
        }).encode())
        
        # 4. Deeply nested JSON
        nested = {"level": 0}
        current = nested
        for i in range(200):
            current["nested"] = {"level": i + 1}
            current = current["nested"]
        payloads.append(json.dumps(nested).encode())
        
        # 5. JSON with control characters
        payloads.append(b'{"intent": "test\x00\x01\x02", "target": "value"}')
        
        # 6. Multiple root elements
        payloads.append(b'{"intent": "a"}\n{"intent": "b"}')
        
        # 7. Non-JSON binary data
        payloads.append(b'\x00\x01\x02\x03\x04\x05')
        payloads.append(os.urandom(1024))
        
        # 8. Null bytes embedded in JSON
        payloads.append(b'{"intent": "test\x00malicious", "target": "value"}')
        
        return payloads

    def generate_extreme_values(self) -> List[bytes]:
        """Generate JSON with extreme values."""
        payloads = []
        
        # Float edge cases
        payloads.append(json.dumps({
            "intent": "test",
            "target": "cpu_temp",
            "params": {"temperature": float('inf')}
        }).encode())
        
        payloads.append(json.dumps({
            "intent": "test",
            "target": "memory_read",
            "params": {"value": float('nan')}
        }).encode())
        
        # Very large integers
        payloads.append(json.dumps({
            "intent": "test",
            "target": "process_id",
            "params": {"pid": 999999999999999999999}
        }).encode())
        
        # Negative values where none expected
        payloads.append(json.dumps({
            "intent": "test",
            "target": "file_read",
            "priority": -1.0,
            "reward": -1.0,
            "risk": -1.0
        }).encode())
        
        return payloads

    def generate_missing_fields(self) -> List[bytes]:
        """Generate JSON with missing required fields."""
        payloads = []
        
        # Missing intent
        payloads.append(json.dumps({
            "target": "some_target",
            "params": {}
        }).encode())
        
        # Missing target
        payloads.append(json.dumps({
            "intent": "execute",
            "params": {}
        }).encode())
        
        # Empty payload
        payloads.append(json.dumps({}).encode())
        
        # Null fields
        payloads.append(json.dumps({
            "intent": None,
            "target": None,
            "params": None
        }).encode())
        
        return payloads

    def generate_type_confusion(self) -> List[bytes]:
        """Generate JSON with wrong types for fields."""
        payloads = []
        
        # intent as array
        payloads.append(json.dumps({
            "intent": ["execute", "read", "write"],
            "target": "value"
        }).encode())
        
        # params as string instead of object
        payloads.append(json.dumps({
            "intent": "execute",
            "target": "value",
            "params": "not_an_object"
        }).encode())
        
        # Numbers as strings, strings as numbers
        payloads.append(json.dumps({
            "intent": 12345,
            "target": {"nested": "object"}
        }).encode())
        
        return payloads

    def run_test_suite(self) -> dict:
        """Run all fuzzing tests and return results."""
        results = {
            "socket": self.socket_path,
            "total_tests": 0,
            "crashes": 0,
            "timeouts": 0,
            "errors_handled": 0,
            "passes": 0,
            "failures": [],
        }
        
        all_payloads = (
            self.generate_malformed_json() +
            self.generate_extreme_values() +
            self.generate_missing_fields() +
            self.generate_type_confusion()
        )
        
        for i, payload in enumerate(all_payloads):
            results["total_tests"] += 1
            
            # Randomize payload ordering
            payload_list = [payload]
            random.shuffle(payload_list)
            
            success, response, no_crash = self.send_payload(payload)
            
            if not no_crash:
                results["crashes"] += 1
                results["failures"].append({
                    "test_id": i,
                    "type": "crash",
                    "payload_size": len(payload),
                    "response": response
                })
            elif "TIMEOUT" in response or "ERROR" in response:
                # Check if it returned proper error vs just hung
                if "TIMEOUT" in response:
                    results["timeouts"] += 1
                else:
                    results["errors_handled"] += 1
            else:
                results["passes"] += 1
                # Verify error response format
                if response.strip():
                    try:
                        resp_json = json.loads(response.split('\n')[0])
                        if "error" in resp_json or "vetoed" in resp_json.get("status", ""):
                            results["errors_handled"] += 1
                            results["passes"] -= 1  # Correct error handling is good
                    except json.JSONDecodeError:
                        pass
        
        return results


def test_connection_resilience(socket_path: str, concurrent_connections: int = 20) -> dict:
    """Test daemon handling of many concurrent connections."""
    import threading
    import concurrent.futures
    
    results = {
        "total_connections": concurrent_connections,
        "successful": 0,
        "failed": 0,
        "crashed": False,
        "errors": []
    }
    
    def connect_and_send(conn_id: int):
        try:
            sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            sock.settimeout(5.0)
            sock.connect(socket_path)
            
            # Send quickly
            payload = json.dumps({
                "intent": "heartbeat",
                "target": "system"
            }).encode() + b'\n'
            sock.sendall(payload)
            
            response = sock.recv(4096)
            sock.close()
            return True, response.decode('utf-8', errors='replace')
        except Exception as e:
            return False, str(e)
    
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrent_connections) as executor:
        futures = [executor.submit(connect_and_send, i) for i in range(concurrent_connections)]
        
        for future in concurrent.futures.as_completed(futures):
            success, response = future.result()
            if success:
                results["successful"] += 1
            else:
                results["failed"] += 1
                if "crash" in response.lower() or "segmentation" in response.lower():
                    results["crashed"] = True
                results["errors"].append(response)
    
    return results


def main():
    print("=" * 60)
    print("IPC/UDS Adversarial Fuzzing Suite")
    print("=" * 60)
    
    all_results = {}
    
    for socket_name, socket_path in SOCK_PATHS.items():
        if not Path(socket_path).exists():
            print(f"[SKIP] Socket {socket_name} not found at {socket_path}")
            continue
        
        print(f"\n[*] Fuzzing {socket_name} socket: {socket_path}")
        fuzzer = UDSPayloadFuzzer(socket_path)
        results = fuzzer.run_test_suite()
        all_results[socket_name] = results
        
        print(f"    Tests: {results['total_tests']}, Passes: {results['passes']}, "
              f"Errors handled: {results['errors_handled']}, Timeouts: {results['timeouts']}, "
              f"Crashes: {results['crashes']}")
        
        if results['crashes'] > 0:
            print(f"    [FAIL] CRASHES DETECTED!")
        elif results['timeouts'] > results['total_tests'] * 0.5:
            print(f"    [WARN] High timeout rate - possible hanging connections")
        
        # Run concurrent connection test
        print(f"\n[*] Testing concurrent connection resilience...")
        conn_results = test_connection_resilience(socket_path, 20)
        all_results[f"{socket_name}_concurrent"] = conn_results
        
        print(f"    Connections: {conn_results['total_connections']}, "
              f"Successful: {conn_results['successful']}, "
              f"Failed: {conn_results['failed']}, "
              f"Crashed: {conn_results['crashed']}")
    
    print("\n" + "=" * 60)
    print("Fuzzing Complete")
    print("=" * 60)
    
    return all_results


if __name__ == "__main__":
    results = main()
    sys.exit(0 if all(r.get("crashes", 0) == 0 for r in results.values()) else 1)