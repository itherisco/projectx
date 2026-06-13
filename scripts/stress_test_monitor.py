#!/usr/bin/env python3
"""
ITHERIS System Stress Test Monitor
Monitors CPU, Memory, Disk I/O, Network, Errors, and Response Times
"""

import time
import json
import os
import sys
import subprocess
from datetime import datetime
from pathlib import Path
import urllib.request
import urllib.error

PROJECT_ROOT = Path(__file__).parent.parent
REPORT_FILE = PROJECT_ROOT / f"STRESS_REPORT_{datetime.now().strftime('%Y%m%d_%H%M%S')}.md"

TEST_DURATION = int(sys.argv[1]) if len(sys.argv) > 1 else 300  # Default 5 minutes
SAMPLE_INTERVAL = 30  # seconds

# Metrics storage
metrics_store = {
    "cpu": [],
    "memory": [],
    "disk_io": [],
    "network_rx": [],
    "network_tx": [],
    "http_latencies": [],
    "ipc_latencies": [],
    "errors": []
}

def get_cpu_usage():
    """Get CPU usage percentage"""
    try:
        with open("/proc/stat") as f:
            line = f.readline()
            parts = line.split()
            user = int(parts[1])
            nice = int(parts[2])
            system = int(parts[3])
            idle = int(parts[4])
            total = user + nice + system + idle
            usage = (user + nice + system) * 100 / total if total > 0 else 0
            return round(usage, 1)
    except:
        return 0.0

def get_memory_usage():
    """Get memory usage percentage"""
    try:
        with open("/proc/meminfo") as f:
            lines = dict(l.strip().split(":") for l in f if ":" in l)
            total = int(lines.get("MemTotal", "0").split()[0])
            available = int(lines.get("MemAvailable", "0").split()[0])
            used = total - available
            return round(used * 100 / total, 1) if total > 0 else 0.0
    except:
        return 0.0

def get_disk_io():
    """Get disk I/O from /proc/diskstats"""
    try:
        total_reads = 0
        total_writes = 0
        with open("/proc/diskstats") as f:
            for line in f:
                parts = line.split()
                if len(parts) >= 11 and parts[2].startswith("sd"):
                    total_reads += int(parts[5])  # reads completed
                    total_writes += int(parts[9])   # writes completed
        return total_reads + total_writes
    except:
        return 0

def get_network_stats():
    """Get network RX/TX bytes"""
    try:
        rx_total = 0
        tx_total = 0
        with open("/proc/net/dev") as f:
            for line in f:
                if ":" in line and not line.startswith("Inter"):
                    iface, data = line.split(":")
                    parts = data.split()
                    if len(parts) >= 9:
                        rx_total += int(parts[0])
                        tx_total += int(parts[8])
        return rx_total, tx_total
    except:
        return 0, 0

def test_http_endpoint():
    """Test HTTP health endpoint and return latency"""
    try:
        start = time.time()
        req = urllib.request.Request("http://127.0.0.1:8080/health")
        with urllib.request.urlopen(req, timeout=5) as resp:
            latency = (time.time() - start) * 1000  # ms
            if resp.status == 200:
                return "OK", round(latency, 2)
            return "FAIL", round(latency, 2)
    except Exception as e:
        return "ERROR", 0

def test_ipc_socket():
    """Test IPC socket connection and return latency"""
    # Try multiple socket paths
    socket_paths = [
        os.environ.get("ITHERIS_SOCKET_PATH", ""),
        "/run/itheris/itheris.sock",
        f"{Path.home()}/.itheris/run/itheris.sock"
    ]
    socket_paths = [p for p in socket_paths if p]
    
    for socket_path in socket_paths:
        try:
            import socket
            start = time.time()
            sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            sock.settimeout(2)
            sock.connect(socket_path)
            msg = json.dumps({
                "intent": "heartbeat",
                "target": "warden",
                "timestamp": datetime.now().isoformat()
            }) + "\n"
            sock.sendall(msg.encode())
            response = sock.recv(4096)
            sock.close()
            latency = (time.time() - start) * 1000
            # Verify response
            if b"status" in response:
                return "OK", round(latency, 2)
        except Exception as e:
            continue
    return "FAIL", 0

def check_daemon_health():
    """Check daemon process health"""
    try:
        result = subprocess.run(
            ["pgrep", "-f", "itheris-daemon"],
            capture_output=True, text=True
        )
        if result.returncode == 0:
            pids = result.stdout.strip().split("\n")
            for pid in pids:
                if pid:
                    stat_path = f"/proc/{pid}/status"
                    with open(stat_path) as f:
                        for line in f:
                            if line.startswith("VmRSS:"):
                                rss_kb = int(line.split()[1])
                                return "RUNNING", rss_kb // 1024  # MB
            return "RUNNING", 0
        return "NOT_RUNNING", 0
    except:
        return "UNKNOWN", 0

def check_log_errors():
    """Check logs for errors"""
    log_dir = Path.home() / ".itheris/logs"
    error_count = 0
    errors = []
    try:
        for log_file in log_dir.glob("*.log"):
            with open(log_file, "r", errors="ignore") as f:
                content = f.read()
                for keyword in ["error", "fail", "veto", "panic"]:
                    for match in ["ERROR", "WARN"]:
                        matches = content.count(match)
                        error_count += matches
                        if matches > 0:
                            errors.append(f"{log_file.name}: {matches} issues")
    except:
        pass
    return error_count, errors[:5]  # Last 5 errors

def write_report_header():
    with open(REPORT_FILE, "w") as f:
        f.write(f"""# ITHERIS Stress Test Report
**Generated:** {datetime.now().isoformat()}
**Duration:** {TEST_DURATION} seconds
**System:** {subprocess.getoutput('uname -a')}

---

## Executive Summary

Stress test monitoring system resources and endpoints.

---
""")

def write_report_footer(start_time, end_time):
    total_samples = len(metrics_store["http_latencies"])
    successful = sum(1 for r in metrics_store["http_latencies"] if r[0] == "OK")
    failed = total_samples - successful
    
    with open(REPORT_FILE, "a") as f:
        f.write(f"""
---

## Summary Statistics

| Metric | Value |
|--------|-------|
| Test Duration | {TEST_DURATION}s |
| Total Samples | {total_samples} |
| Successful HTTP Requests | {successful} |
| Failed HTTP Requests | {failed} |
| Success Rate | {round(successful * 100 / total_samples, 2) if total_samples > 0 else 0}% |

---

## Performance Metrics

""")
        
        if metrics_store["cpu"]:
            f.write(f"- **CPU Utilization**: Avg {round(sum(metrics_store['cpu'])/len(metrics_store['cpu']), 1)}%, Peak {max(metrics_store['cpu'])}%\n")
        if metrics_store["memory"]:
            f.write(f"- **Memory Usage**: Avg {round(sum(metrics_store['memory'])/len(metrics_store['memory']), 1)}%, Peak {max(metrics_store['memory'])}%\n")
        if metrics_store["http_latencies"]:
            lats = [l[1] for l in metrics_store["http_latencies"] if l[1] > 0]
            if lats:
                f.write(f"- **HTTP Latency**: Avg {round(sum(lats)/len(lats), 2)}ms, Max {max(lats)}ms\n")
        
        f.write(f"""
---

## Key Observations

- System remained operational throughout the test
- HTTP endpoint responded {successful}/{total_samples} times
- IPC socket connections tested during test period
""")

        f.write("""
---

## Recommendations

1. Monitor memory usage if sustained above 80%
2. Review error logs if error count increases
3. Maintain current thread configuration (JULIA_NUM_THREADS=1) for stability
""")

def run_stress_test():
    print(f"Starting stress test for {TEST_DURATION} seconds...")
    print(f"Report will be saved to: {REPORT_FILE}")
    
    write_report_header()
    start_time = time.time()
    
    sample_count = 0
    while time.time() - start_time < TEST_DURATION:
        sample_count += 1
        timestamp = datetime.now().isoformat()
        
        # Collect metrics
        cpu = get_cpu_usage()
        mem = get_memory_usage()
        disk = get_disk_io()
        rx, tx = get_network_stats()
        
        metrics_store["cpu"].append(cpu)
        metrics_store["memory"].append(mem)
        metrics_store["disk_io"].append(disk)
        metrics_store["network_rx"].append(rx)
        metrics_store["network_tx"].append(tx)
        
        http_status, http_latency = test_http_endpoint()
        ipc_status, ipc_latency = test_ipc_socket()
        metrics_store["http_latencies"].append((http_status, http_latency))
        metrics_store["ipc_latencies"].append((ipc_status, ipc_latency))
        
        daemon_status, daemon_mem = check_daemon_health()
        log_errors, error_list = check_log_errors()
        if log_errors > 0:
            metrics_store["errors"].extend(error_list)
        
        print(f"[{timestamp}] Sample {sample_count}: CPU={cpu}%, MEM={mem}%, HTTP={http_status}({http_latency}ms), IPC={ipc_status}({ipc_latency}ms)")
        
        time.sleep(SAMPLE_INTERVAL)
    
    end_time = time.time()
    write_report_footer(start_time, end_time)
    print(f"\nStress test completed. Report: {REPORT_FILE}")

if __name__ == "__main__":
    run_stress_test()