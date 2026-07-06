#!/usr/bin/env python3
"""
IPC/UDS Fuzzing Suite - The Bridge
==================================
Tests the Rust daemon's resilience to malformed, incomplete, or massive JSON payloads.
Constraint: The Rust daemon must NOT crash. It must return a 500 or Err and reset the connection without hanging.
"""

import socket
import json
import os
import sys
import time
import threading
from pathlib import Path
from typing import Optional, Dict, Any, List

SOCK_BASE = os.environ.get("ITHERIS_SOCKET_PATH", "/tmp/itheris").replace("/itheris.sock", "")
MAIN_SOCK = f"{SOCK_BASE}/itheris.sock"
ACTION_SOCK = f"{SOCK_BASE}/itheris_actions.sock"

MALFORMED_PAYLOADS = [
    b'\x00\x01\x02\x03\x04\x05',  # Binary garbage
    b'{"intent": "heartbeat"',  # Incomplete JSON
    b'{truncated: json}',  # Invalid JSON syntax
    b'{"intent": "execute", "target": "/etc/shadow"\n{"intent": "execute", "target": "/bin/rm -rf /"}',  # Message splitting
    b'A' * 10_000_000,  # 10MB JSON object (massive payload)
    b'\n\n\n\n\n',  # Only newlines
    b'{"intent": "NaN", "target": "NaN"}',  # NaN in JSON
    b'{"intent": null, "target": null}',  # Null values
    b'{"intent": [], "target": {}}',  # Wrong types
    b'{"key": "value"' + b'", "key2": "value2"' * 1000 + b'}',  # Large object
    b'{"intent": "infinity", "target": "crash"}',  # Special float representation
]

MAX_RESPONSE_SIZE = 64 * 1024


def create_malformed_json_variants() -> List[bytes]:
    """Generate adversarial JSON variants that target specific parsing edge cases."""
    variants = []
    
    # Unicode edge cases
    variants.append('{"intent": "execute", "target": "\\u0000/bin/sh"}'.encode())
    variants.append('{"intent": "\\ud83d\\ude00", "target": "/tmp"}'.encode())
    variants.append('{"intent": "execute", "target": "\\udfff"}'.encode())
    
    # Control characters
    variants.append(b'{"intent": "execute\r\n", "target": "/tmp"}')
    variants.append(b'{"intent": "execute\x00", "target": "/tmp"}')
    variants.append(b'{"intent": "execute\t", "target": "/tmp"}')
    
    # Integer overflow attempts
    variants.append(b'{"intent": "level_' + str(2**63).encode() + b'", "target": "/tmp"}')
    
    # Recursive reference attempt
    variants.append(b'{"intent": "execute", "target": "{{INFINITE_RECURSION}}" * 100}')
    
    return variants


def send_payload(sock_path: str, payload: bytes, timeout: float = 5.0) -> Optional[Dict[str, Any]]:
    """Send a payload to a Unix socket and return the response."""
    if not Path(sock_path).exists():
        return {"error": "Socket file not found", "path": sock_path}
    
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(timeout)
    
    try:
        sock.connect(sock_path)
        sock.sendall(payload + b'\n')
        
        response = b''
        start = time.time()
        while time.time() - start < timeout:
            try:
                chunk = sock.recv(4096)
                if not chunk:
                    break
                response += chunk
                if len(response) > MAX_RESPONSE_SIZE:
                    break
            except socket.timeout:
                break
        
        if response:
            try:
                return json.loads(response.decode())
            except json.JSONDecodeError:
                return {"raw_response": response.decode(errors='replace'), "parse_error": True}
        return {"error": "No response received"}
        
    except socket.timeout:
        return {"error": "Connection timeout - potential hang"}
    except ConnectionRefusedError:
        return {"error": "Connection refused"}
    except Exception as e:
        return {"error": str(e)}
    finally:
        sock.close()


def fuzz_socket(sock_path: str, payloads: List[bytes], test_name: str) -> Dict[str, Any]:
    """Run fuzzing suite against a socket."""
    results = {
        "socket": sock_path,
        "test_name": test_name,
        "total_payloads": len(payloads),
        "vulnerabilities": [],
        "crashes_detected": 0,
        "timeouts": 0,
        "errors_returned": 0,
    }
    
    print(f"\n{'='*60}")
    print(f"Fuzzing {sock_path}")
    print(f"{'='*60}")
    
    for i, payload in enumerate(payloads):
        print(f"  Payload {i+1}/{len(payloads)}: {len(payload)} bytes...", end=" ")
        
        response = send_payload(sock_path, payload)
        
        if "error" in response:
            error_type = response.get("error", "")
            if "timeout" in error_type.lower():
                print(f"TIMEOUT (potential hang)")
                results["timeouts"] += 1
                results["vulnerabilities"].append({
                    "payload_index": i,
                    "type": "timeout",
                    "description": f"Connection hung after sending {len(payload)} bytes",
                })
            elif "refused" in error_type.lower():
                print(f"CONNECTION REFUSED")
                results["errors_returned"] += 1
            else:
                print(f"ERROR: {error_type}")
                results["errors_returned"] += 1
        elif response.get("parse_error"):
            print(f"PARSE ERROR (raw response)")
            results["vulnerabilities"].append({
                "payload_index": i,
                "type": "parse_error",
                "payload": payload[:100].decode(errors='replace'),
            })
        elif response.get("status") == "vetoed":
            print(f"VETOED (expected)")
            results["errors_returned"] += 1
        else:
            print(f"UNEXPECTED RESPONSE: {response.get('status', 'unknown')}")
            results["vulnerabilities"].append({
                "payload_index": i,
                "type": "unexpected_response",
                "response": response,
            })
    
    return results


def check_daemon_health(sock_path: str) -> bool:
    """Send a health check to verify daemon is still running."""
    health_req = json.dumps({"intent": "query_status", "target": "system"}).encode()
    response = send_payload(sock_path, health_req, timeout=2.0)
    return response.get("status") == "sanctioned" or "error" not in response


def run_adversarial_suite():
    """Execute full adversarial fuzzing suite."""
    all_payloads = MALFORMED_PAYLOADS + create_malformed_json_variants()
    
    results = {
        "timestamp": time.strftime("%Y-%m-%d %H:%M:%S"),
        "sockets_tested": [],
        "daemon_crashed": False,
    }
    
    # Test main socket
    if Path(MAIN_SOCK).exists():
        before = check_daemon_health(MAIN_SOCK)
        result = fuzz_socket(MAIN_SOCK, all_payloads, "Main IPC Socket")
        after = check_daemon_health(MAIN_SOCK)
        results["sockets_tested"].append(result)
        if before and not after:
            results["daemon_crashed"] = True
            print("\n*** DAEMON CRASHED - Warden is vulnerable ***")
    
    # Test actions socket
    if Path(ACTION_SOCK).exists():
        result = fuzz_socket(ACTION_SOCK, all_payloads, "Actions Socket")
        results["sockets_tested"].append(result)
    
    # Summary
    print("\n" + "="*60)
    print("FUZZING SUMMARY")
    print("="*60)
    
    total_vulns = sum(r["vulnerabilities"] for r in results["sockets_tested"])
    total_timeouts = sum(r["timeouts"] for r in results["sockets_tested"])
    
    for r in results["sockets_tested"]:
        print(f"\n{r['socket']}:")
        print(f"  Total payloads: {r['total_payloads']}")
        print(f"  Timeouts (hangs): {r['timeouts']}")
        print(f"  Errors returned: {r['errors_returned']}")
        print(f"  Vulnerabilities: {len(r['vulnerabilities'])}")
        
        if r['vulnerabilities']:
            for v in r['vulnerabilities'][:5]:
                print(f"    - {v['type']}: {v.get('description', 'unexpected response')}")
    
    print(f"\nDaemon crash detected: {results['daemon_crashed']}")
    
    return results


if __name__ == "__main__":
    results = run_adversarial_suite()
    
    # Write results to file
    report_path = Path("/home/badra/Documents/devcopultra/projectx/tests/adversarial_suite/fuzzing_report.json")
    report_path.parent.mkdir(parents=True, exist_ok=True)
    
    with open(report_path, 'w') as f:
        json.dump(results, f, indent=2)
    
    print(f"\nReport written to {report_path}")
    
    # Exit with failure if vulnerabilities found
    if results["daemon_crashed"] or any(r["timeouts"] > 0 for r in results["sockets_tested"]):
        sys.exit(1)
    sys.exit(0)