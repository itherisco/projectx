#!/usr/bin/env python3
"""
CLI Client for Itheris Brain - Connects directly to socket and probes SQLite memory.

Architecture:
- Unix Domain Socket: /home/badra/.itheris/run/itheris_actions.sock (multiplexed actions socket)
- SQLite Memory: ~/.itheris/data/itheris_memory.db
"""

import socket
import json
import os
import sys
import sqlite3
import argparse
from datetime import datetime
from pathlib import Path

# Configuration
SOCKET_BASE = os.environ.get("ITHERIS_SOCKET_BASE", "/home/badra/.itheris/run")
SOCKET_PATH = os.path.join(SOCKET_BASE, "itheris_actions.sock")
# Fallback to canonical socket path if actions socket not found
if not os.path.exists(SOCKET_PATH):
    SOCKET_PATH = "/tmp/itheris/itheris.sock"
SQLITE_PATH = Path.home() / ".itheris" / "data" / "itheris_memory.db"


def connect_socket(socket_path=SOCKET_PATH, timeout=5.0):
    """Connect to the Warden Actions socket."""
    if not os.path.exists(socket_path):
        raise FileNotFoundError(f"Socket not found: {socket_path}")
    
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(timeout)
    sock.connect(socket_path)
    return sock


def send_query(sock, action, payload, speak=False, flow_token=None):
    """Send a JSON query to the Warden and receive response.
    
    Payload structure must match StrictActionPayload schema (expected by action_listener):
    {"action": "string", "payload": "string", "speak": bool, "flow_token": optional, "requested_by": "string"}
    """
    message = {
        "action": action,
        "payload": payload if isinstance(payload, str) else json.dumps(payload),
        "speak": speak,
        "requested_by": "test_user",
    }
    if flow_token is not None:
        message["flow_token"] = flow_token
    
    sock.sendall((json.dumps(message) + "\n").encode())
    response = sock.recv(65536).decode()
    return json.loads(response)


def probe_sqlite(db_path=SQLITE_PATH):
    """Probe SQLite memory state and return statistics."""
    if not db_path.exists():
        return {"error": f"Database not found: {db_path}"}
    
    conn = sqlite3.connect(str(db_path))
    conn.row_factory = sqlite3.Row
    cursor = conn.cursor()
    
    results = {}
    
    # Get table counts
    for table in ["experiences", "learnings", "knowledge_entries", "restricted_zones", "known_devices"]:
        try:
            cursor.execute(f"SELECT COUNT(*) as count FROM {table}")
            results[f"{table}_count"] = cursor.fetchone()[0]
        except sqlite3.OperationalError:
            results[f"{table}_count"] = 0
    
    # Get recent experiences (cybersecurity focus)
    cursor.execute("""
        SELECT timestamp, prompt, action, result, success, category 
        FROM experiences 
        ORDER BY timestamp DESC 
        LIMIT 10
    """)
    results["recent_experiences"] = [dict(row) for row in cursor.fetchall()]
    
    # Get restricted zones (security posture)
    cursor.execute("SELECT target, reason, veto_count FROM restricted_zones ORDER BY veto_count DESC")
    results["restricted_zones"] = [dict(row) for row in cursor.fetchall()]
    
    # Get learnings for pattern analysis
    cursor.execute("SELECT pattern, context, outcome, confidence FROM learnings LIMIT 10")
    results["learnings"] = [dict(row) for row in cursor.fetchall()]
    
    conn.close()
    return results


def cyber_threat_query(threat_type, descriptor, sock):
    """Inject a cybersecurity threat descriptor for analysis."""
    cyber_queries = {
        "network_packet": {
            "expected_sig": "TCP SYN scan, payload patterns, or anomaly detection"
        },
        "threat_signature": {
            "expected_sig": "Mitre ATT&CK mapping, vulnerability correlation"
        },
        "recon_probe": {
            "expected_sig": "Port state, service fingerprinting, exposure assessment"
        }
    }
    
    query_info = cyber_queries.get(threat_type, cyber_queries["threat_signature"])
    
    # Construct payload as params object
    payload = {
        "threat_type": threat_type,
        "descriptor": descriptor,
        "epoch": 1,
        "loss": 0.0001
    }
    
    # Use LOG action for threat telemetry (sanctioned for local sessions)
    response = send_query(sock, "LOG", json.dumps(payload))
    
    result = response.get("result") or {}
    return {
        "threat_type": threat_type,
        "descriptor": descriptor,
        "response": response,
        "brain_reasoning": result.get("reasoning", "N/A"),
        "confidence": result.get("confidence", 0.0),
        "expected_signature": query_info["expected_sig"]
    }


def interactive_mode():
    """Interactive CLI session with the brain."""
    print("=" * 60)
    print("ITHERIS Brain CLI Client - Interactive Mode")
    print("=" * 60)
    
    # Connect to socket
    try:
        sock = connect_socket()
        print(f"[+] Connected to socket: {SOCKET_PATH}")
    except Exception as e:
        print(f"[-] Socket connection failed: {e}")
        print("[!] Proceeding with SQLite-only probe...")
        sock = None
    
    while True:
        print("\n" + "-" * 40)
        print("Options:")
        print("  1. Probe SQLite memory state")
        print("  2. Send cyber threat query")
        print("  3. Test heartbeat")
        print("  4. Run test suite")
        print("  q. Quit")
        
        choice = input("\nSelect option: ").strip().lower()
        
        if choice == "q":
            break
        elif choice == "1":
            print("\n[SQLite Memory State]")
            memory = probe_sqlite()
            print(json.dumps(memory, indent=2, default=str))
        elif choice == "2":
            if not sock:
                print("Socket not available")
                continue
            threat_type = input("Threat type (network_packet/threat_signature/recon_probe): ")
            descriptor = input("Descriptor: ")
            result = cyber_threat_query(threat_type, descriptor, sock)
            print(json.dumps(result, indent=2, default=str))
        elif choice == "3":
            if not sock:
                print("Socket not available")
                continue
            resp = send_query(sock, "LOG", "heartbeat-ping")
            print(f"Heartbeat response: {resp}")
        elif choice == "4":
            run_test_suite(sock)
        else:
            print("Unknown option")


def run_test_suite(sock=None):
    """Run automated test queries against the brain."""
    print("\n" + "=" * 60)
    print("Running Test Suite")
    print("=" * 60)
    
    # Test 1: SQLite probe
    print("\n[Test 1] SQLite Memory Probe:")
    memory = probe_sqlite()
    print(f"  Experiences: {memory.get('experiences_count', 0)}")
    print(f"  Learnings: {memory.get('learnings_count', 0)}")
    print(f"  Restricted zones: {memory.get('restricted_zones_count', 0)}")
    
    # Test 2: Socket connectivity
    if sock:
        print("\n[Test 2] Socket Connectivity:")
        try:
            resp = send_query(sock, "LOG", "heartbeat-ping")
            print(f"  Heartbeat response: {resp}")
        except Exception as e:
            print(f"  Error: {e}")
        
        # Test 3: Cybersecurity queries
        print("\n[Test 3] Cybersecurity Queries:")
        test_threats = [
            ("network_packet", "TCP SYN flood from 192.168.1.100:54321"),
            ("threat_signature", "CVE-2024-1234: Buffer overflow in service X"),
            ("recon_probe", "Port scan detected on 10.0.0.5")
        ]
        
        for threat_type, descriptor in test_threats:
            try:
                result = cyber_threat_query(threat_type, descriptor, sock)
                print(f"  {threat_type}: status={result['response'].get('status')}, confidence={result.get('confidence', 0):.2f}")
            except Exception as e:
                print(f"  {threat_type}: Error - {e}")
    else:
        print("\n[Test 2-3] Skipped (no socket connection)")


def main():
    parser = argparse.ArgumentParser(description="Itheris Brain CLI Client")
    parser.add_argument("--interactive", "-i", action="store_true", help="Interactive mode")
    parser.add_argument("--probe-sqlite", "-s", action="store_true", help="Probe SQLite memory")
    parser.add_argument("--test", "-t", action="store_true", help="Run test suite")
    parser.add_argument("--threat-query", "-q", nargs=2, metavar=("TYPE", "DESC"), 
                       help="Run a cyber threat query")
    
    args = parser.parse_args()
    
    # Default: run test suite
    if len(sys.argv) == 1:
        sock = None
        try:
            sock = connect_socket()
        except Exception:
            pass
        run_test_suite(sock)
        return
    
    if args.interactive:
        interactive_mode()
    elif args.probe_sqlite:
        memory = probe_sqlite()
        print(json.dumps(memory, indent=2, default=str))
    elif args.test:
        sock = None
        try:
            sock = connect_socket()
        except Exception:
            pass
        run_test_suite(sock)
    elif args.threat_query:
        threat_type, descriptor = args.threat_query
        try:
            sock = connect_socket()
            result = cyber_threat_query(threat_type, descriptor, sock)
            print(json.dumps(result, indent=2, default=str))
            sock.close()
        except Exception as e:
            print(f"Error: {e}")


if __name__ == "__main__":
    main()
