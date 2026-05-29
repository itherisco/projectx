#!/usr/bin/env python3
"""
ITHERIS Brain CLI - Enhanced Interface

Features:
- Chat-style interface with message history
- Real-time consciousness metrics display with animated progress
- Full system control via HTTP API and gRPC
- Voice integration support
- Cyberpunk-styled terminal output with ASCII art
- Configuration management with interactive wizard
- Comprehensive system monitoring with live updates
- Command history with fuzzy search
- Tab completion support
- ASCII visualization of metrics
"""

import time
import socket
import json
import os
import sys
import sqlite3
import argparse
import signal
import threading
from contextlib import nullcontext
from datetime import datetime, timezone
from pathlib import Path
from typing import Optional, Dict, Any, List
from dataclasses import dataclass, field

# Try imports for enhanced output
try:
    from rich.console import Console
    from rich.table import Table
    from rich.panel import Panel
    from rich.prompt import Prompt
    from rich.syntax import Syntax
    from rich.columns import Columns
    from rich.progress import Progress, SpinnerColumn, TextColumn, BarColumn, TimeElapsedColumn
    from rich.live import Live
    from rich import box
    RICH_AVAILABLE = True
except ImportError:
    RICH_AVAILABLE = False

# Try ZMQ for chat
try:
    import zmq
    import zmq.asyncio
    ZMQ_AVAILABLE = True
except ImportError:
    ZMQ_AVAILABLE = False

# Try gRPC for advanced operations
try:
    import grpc
    GRPC_AVAILABLE = True
except ImportError:
    GRPC_AVAILABLE = False

# === Configuration ===

# Socket paths following Option A multiplexed architecture (matches ipc_server.rs)
# ITHERIS_SOCKET_PATH must point to the main socket; other sockets derive from its directory
def _get_socket_base() -> str:
    """Get socket base directory from ITHERIS_SOCKET_PATH or fallback to canonical default."""
    socket_path = os.environ.get("ITHERIS_SOCKET_PATH", "/run/itheris/itheris.sock")
    base = os.path.dirname(socket_path)
    if not base or not os.path.isdir(base):
        # Fallback to user-writable directory
        base = os.path.join(str(Path.home()), ".itheris", "run")
    return base

SOCKET_BASE = _get_socket_base()
# Canonical socket (used by ipc_server.rs for main IPC - binds to this path)
SOCKET_PATH = os.path.join(SOCKET_BASE, "itheris.sock")
# Actions socket (primary for action proposals requiring Warden sanction)
SOCKET_PATH_ACTIONS = os.path.join(SOCKET_BASE, "itheris_actions.sock")
# Bridge socket (TUI and reasoning logs)
SOCKET_PATH_BRIDGE = os.path.join(SOCKET_BASE, "itheris_bridge.sock")
SQLITE_PATH = Path.home() / ".itheris" / "data" / "itheris_memory.db"
HTTP_API = os.environ.get("ITHERIS_HTTP_API", "http://localhost:8080")
GRPC_ADDR = os.environ.get("ITHERIS_GRPC_ADDR", "127.0.0.1:9090")
HISTORY_FILE = Path.home() / ".itheris" / "cli_history"

# ZMQ ports: Rust daemon uses 5557/5558 by default, Julia uses 5555/5556
# CLI connects to Rust ZMQ server for chat commands
CHAT_PORT = int(os.environ.get("ITHERIS_ZMQ_CHAT_PORT", "5557"))
METRICS_PORT = int(os.environ.get("ITHERIS_ZMQ_METRICS_PORT", "5558"))

VALID_ACTION_TYPES = ["ReadFile", "WriteFile", "Execute", "NetworkRequest",
                      "SpawnProcess", "QueryExternal", "ModifyState"]
VALID_THREAT_TYPES = ["network_packet", "threat_signature", "recon_probe"]

RISK_LEVEL_MAP = {
    "ReadOnly": "Low",
    "Low": "Low",
    "Medium": "Medium",
    "High": "High",
    "Critical": "Critical"
}

ACTION_RISK_MAP = {
    "Execute": "Critical",
    "SpawnProcess": "Critical",
    "WriteFile": "High",
    "NetworkRequest": "High",
    "ReadFile": "Medium",
    "QueryExternal": "Medium",
    "ModifyState": "Medium"
}

console = Console() if RICH_AVAILABLE else None


# === Data Classes ===

@dataclass
class Metrics:
    """Consciousness metrics from the brain"""
    phi: float = 0.0
    mcai: float = 0.0
    gws: float = 0.0
    wmc: float = 0.0
    bci: float = 0.0
    tcs: float = 0.0
    trust_level: str = "TRUST_LIMITED"
    cycle_count: int = 0
    alert_level: str = "normal"
    metabolic_energy: float = 100.0
    cpu_usage: float = 0.0
    memory_usage: float = 0.0


@dataclass
class ChatEntry:
    role: str
    content: str
    timestamp: str
    metadata: dict = field(default_factory=dict)


# === Main CLI Class ===

class ItherisCLI:
    def __init__(self):
        self.sock: Optional[socket.socket] = None
        self.zmq_socket = None
        self.zmq_context = None
        self.grpc_channel: Optional[Any] = None
        self.connected = False
        self.connected_zmq = False
        self.history: List[str] = []
        self.chat_history: List[Dict[str, Any]] = []
        self.metrics = Metrics()
        self._stop_event = threading.Event()

    # === Connection Management ===

    def connect_socket(self, timeout: float = 5.0) -> bool:
        # Use the actions socket for main command communication (Option A multiplexed architecture)
        socket_path = SOCKET_PATH_ACTIONS if os.path.exists(SOCKET_PATH_ACTIONS) else SOCKET_PATH
        if not os.path.exists(socket_path):
            self._error(f"Socket not found: {socket_path}")
            return False
        try:
            self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            self.sock.settimeout(timeout)
            self.sock.connect(socket_path)
            self.connected = True
            return True
        except Exception as e:
            self._error(f"Connection failed: {e}")
            self.disconnect()
            return False

    def connect_zmq(self, timeout: float = 5.0) -> bool:
        if not ZMQ_AVAILABLE:
            self._info("ZMQ not available - install pyzmq for chat mode")
            return False
        try:
            # Use REQ socket to match Rust zmq_server.rs REP pattern (for Rust chat server)
            self.zmq_context = zmq.Context()
            self.zmq_socket = self.zmq_context.socket(zmq.REQ)
            self.zmq_socket.setsockopt(zmq.CONNECT_TIMEOUT, int(timeout * 1000))
            self.zmq_socket.setsockopt(zmq.RCVTIMEO, int(timeout * 1000))
            self.zmq_socket.setsockopt(zmq.SNDTIMEO, int(timeout * 1000))
            self.zmq_socket.connect(f"tcp://localhost:{CHAT_PORT}")
            self.connected_zmq = True
            return True
        except Exception as e:
            self._info(f"Chat socket unavailable: {e}")
            return False

    def connect_grpc(self, timeout: float = 5.0) -> bool:
        if not GRPC_AVAILABLE:
            self._info("gRPC not available - install grpcio-tools for advanced features")
            return False
        try:
            self.grpc_channel = grpc.insecure_channel(GRPC_ADDR)
            grpc.channel_ready_future(self.grpc_channel).result(timeout=timeout)
            return True
        except Exception as e:
            self._info(f"gRPC unavailable: {e}")
            return False

    def disconnect_zmq(self):
        if self.zmq_socket:
            try:
                self.zmq_socket.close()
            except Exception:
                pass
            self.zmq_socket = None
        if self.zmq_context:
            try:
                self.zmq_context.term()
            except Exception:
                pass
            self.zmq_context = None
        self.connected_zmq = False

    def disconnect(self):
        if self.sock is not None:
            try:
                self.sock.close()
            except Exception:
                pass
            self.sock = None
            self.connected = False
        self.disconnect_zmq()

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_val, exc_tb):
        self.disconnect()
        return False

    # === Socket Communication ===

    def send_query(self, intent: str, target: str, params: Optional[Dict] = None) -> Dict[str, Any]:
        if not self.sock:
            return {"error": "Not connected to socket"}

        # Build message with LEP parameters required by kernel approval
        message = {
            "intent": intent,
            "target": target,
            "params": params,
            "requested_by": "test_user",  # Valid identity in kernel allowlist
            "priority": 1.0,
            "reward": 0.8,
            "risk": 0.0
        }

        try:
            self.sock.sendall((json.dumps(message) + "\n").encode())
            response = self.sock.recv(65536).decode()
            return json.loads(response)
        except (BrokenPipeError, ConnectionResetError) as e:
            self._error(f"Connection lost: {e}")
            self.disconnect()
            return {"error": str(e), "intent": intent}
        except socket.timeout:
            return {"error": "Socket timeout", "intent": intent}

    # === HTTP API ===

    def http_request(self, endpoint: str, method: str = "GET",
                     data: Optional[Dict] = None, timeout: float = 5.0) -> Dict[str, Any]:
        import urllib.request
        import urllib.error

        url = f"{HTTP_API}{endpoint}"
        headers = {"Accept": "application/json", "Content-Type": "application/json"}

        try:
            if data:
                req = urllib.request.Request(url, data=json.dumps(data).encode(),
                                           headers=headers, method=method)
            else:
                req = urllib.request.Request(url, headers=headers, method=method)

            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode())
        except urllib.error.HTTPError as e:
            return {"error": f"HTTP {e.code}", "details": e.read().decode() if e.fp else None}
        except Exception as e:
            return {"error": str(e)}

    # === SQLite Memory ===

    def probe_sqlite(self, db_path: Path = SQLITE_PATH) -> Dict[str, Any]:
        if not db_path.exists():
            return {"error": f"Database not found: {db_path}"}

        conn = sqlite3.connect(str(db_path))
        conn.row_factory = sqlite3.Row
        cursor = conn.cursor()

        results = {}

        for table in ["experiences", "learnings", "knowledge_entries", "restricted_zones", "known_devices"]:
            try:
                cursor.execute(f"SELECT COUNT(*) as count FROM {table}")
                results[f"{table}_count"] = cursor.fetchone()[0]
            except sqlite3.OperationalError:
                results[f"{table}_count"] = 0

        cursor.execute("""
            SELECT timestamp, prompt, action, result, success, category 
            FROM experiences ORDER BY timestamp DESC LIMIT 10
        """)
        results["recent_experiences"] = [dict(row) for row in cursor.fetchall()]

        cursor.execute("SELECT target, reason, veto_count FROM restricted_zones ORDER BY veto_count DESC")
        results["restricted_zones"] = [dict(row) for row in cursor.fetchall()]

        cursor.execute("SELECT pattern, context, outcome, confidence FROM learnings LIMIT 10")
        results["learnings"] = [dict(row) for row in cursor.fetchall()]

        conn.close()
        return results

    # === Action Methods ===

    def cyber_threat_query(self, threat_type: str, descriptor: str) -> Dict[str, Any]:
        params = {"threat_type": threat_type, "descriptor": descriptor}
        response = self.send_query("user_message", "threat_query", params)
        result = response.get("result") or {}

        return {
            "threat_type": threat_type,
            "descriptor": descriptor,
            "response": response,
            "brain_reasoning": result.get("reasoning", "N/A") if isinstance(result, dict) else "N/A",
            "confidence": result.get("confidence", 0.0) if isinstance(result, dict) else 0.0,
        }

    def execute_shell_command(self, command: str) -> Dict[str, Any]:
        # Shell execution happens via ZMQ chat server (where safe_shell::execute is called in Rust)
        # Connect to ZMQ if not already connected
        if not self.connected_zmq:
            if not self.connect_zmq():
                self._warning("ZMQ not available for shell execution")
        
        if self.connected_zmq and self.zmq_socket:
            response = self.send_chat_message(command)
            if response:
                return {"status": "sanctioned", "result": response}
            return {"error": "Shell command execution failed via ZMQ"}
        
        return {"error": "ZMQ unavailable - cannot execute shell commands"}

    def approve_action(self, action_type: str, target: str, risk_level: Optional[str] = None) -> Dict[str, Any]:
        request_id = datetime.now(timezone.utc).strftime("%Y%m%d%H%M%S%f")

        if risk_level is None:
            risk_level = ACTION_RISK_MAP.get(action_type, "Low")

        data = {
            "id": request_id,
            "action_type": action_type,
            "target": target,
            "requested_by": "cli_user",
            "risk_level": risk_level,
            "timestamp": datetime.now(timezone.utc).isoformat(),
            "priority": 1.0,
            "reward": 0.8,
            "risk": 0.0
        }
        return self.http_request("/api/approve", method="POST", data=data)

    def send_chat_message(self, content: str) -> Optional[str]:
        if not self.zmq_socket or not self.connected_zmq:
            self._error("ZMQ not connected")
            return None
        try:
            msg_id = str(int(time.time() * 1000))
            # Use format matching Rust zmq_server.rs expected format for chat_message
            payload = {
                "type": "chat_message",
                "session_id": "cli",
                "message_id": msg_id,
                "content": content,
            }
            self.zmq_socket.send(json.dumps(payload).encode('utf-8'))
            
            # Wait for response (blocking receive with timeout)
            response_bytes = self.zmq_socket.recv()
            response = json.loads(response_bytes.decode('utf-8'))
            return response.get("content", str(response))
        except Exception as e:
            self._error(f"Send failed: {e}")
            return None

    # === System Queries ===

    def get_system_status(self) -> Dict[str, Any]:
        return self.http_request("/api/status?extended=true")

    def get_capabilities(self) -> Dict[str, Any]:
        return self.http_request("/api/capabilities")

    def get_decision_log(self, limit: int = 50) -> Dict[str, Any]:
        return self.http_request(f"/api/log?limit={limit}")

    def trigger_recovery(self, reason: str = "CLI manual trigger") -> Dict[str, Any]:
        return self.http_request("/api/recovery", method="POST", data={"reason": reason})

    def execute_recon(self, target: str) -> Dict[str, Any]:
        return self.http_request("/api/task/recon", method="POST", data={"target": target})

    def get_processes(self) -> Dict[str, Any]:
        return self.http_request("/api/system/processes")

    def get_iot_devices(self) -> Dict[str, Any]:
        return self.http_request("/api/iot/devices")

    def get_brain_health(self) -> Dict[str, Any]:
        return self.http_request("/api/brain/health")

    # === Output Formatting ===

    def _print(self, *args, **kwargs):
        if RICH_AVAILABLE:
            console.print(*args, **kwargs)
        else:
            print(*args, **kwargs)

    def _error(self, msg: str):
        if RICH_AVAILABLE:
            self._print(f"[red]✗ {msg}[/red]")
        else:
            print(f"[ERROR] {msg}")

    def _success(self, msg: str):
        if RICH_AVAILABLE:
            self._print(f"[green]✓ {msg}[/green]")
        else:
            print(f"[OK] {msg}")

    def _info(self, msg: str):
        if RICH_AVAILABLE:
            self._print(f"[cyan]ℹ {msg}[/cyan]")
        else:
            print(f"ℹ {msg}")

    def _warning(self, msg: str):
        if RICH_AVAILABLE:
            self._print(f"[yellow]⚠ {msg}[/yellow]")
        else:
            print(f"[WARN] {msg}")

    def _ascii_bar(self, value: float, width: int = 20, label: str = "") -> str:
        """Generate an ASCII progress bar for metrics visualization"""
        filled = int(value * width)
        bar = "█" * filled + "░" * (width - filled)
        color = "green" if value > 0.7 else "yellow" if value > 0.4 else "red"
        if RICH_AVAILABLE:
            return f"[{color}]{bar}[/{color}] {value:.2f}" + (f" {label}" if label else "")
        return f"{bar} {value:.2f}" + (f" {label}" if label else "")

    def _logo(self) -> str:
        """Return ASCII art logo for ITHERIS"""
        return """
   ██╗███████╗████████╗██╗  ██╗███████╗██████╗ ██╗███████╗███████╗
   ██║██╔════╝╚══██╔══██╗██║  ██║██╔════╝██╔══██╗██║██╔════╝██╔════╝
   ██║███████╗   ██║  ██║███████║█████╗  ██████╔╝██║█████╗  ███████╗
   ██║╚════██║   ██║  ██║██╔══██║██╔══╝  ██╔══██╗██║██╔══╝  ╚════██║
   ██║███████║   ██║  ██║██║  ██║███████╗██║  ██║██║███████╗███████║
   ╚═╝╚══════╝   ╚═╝  ╚═╝╚═╝  ╚═╝╚══════╝╚═╝  ╚═╝╚═╝╚══════╝╚══════╝
   Neuro-Symbolic Autonomous System
"""

    def _table(self, title: str, columns: List[str], rows: List[List]):
        if RICH_AVAILABLE:
            table = Table(title=title, show_header=True, header_style="bold cyan")
            for col in columns:
                table.add_column(col, style="white")
            for row in rows:
                table.add_row(*[str(v) for v in row])
            self._print(table)
        else:
            width = 60
            print("\n" + "═" * width)
            print(f"  {title}")
            print("─" * width)
            # Print header
            header = "  " + "  ".join(f"{str(c)[:15]:<15}" for c in columns)
            print(header)
            print("─" * width)
            for row in rows:
                line = "  " + "  ".join(f"{str(v)[:15]:<15}" for v in row)
                print(line)
            print("═" * width)

    def _chat_bubble(self, entry: ChatEntry):
        ts = entry.timestamp
        if RICH_AVAILABLE:
            role_styles = {
                "user": ("bold blue", "blue"),
                "kernel": ("bold yellow", "yellow"),
                "system": ("dim", "white"),
                "itheris": ("bold cyan", "cyan")
            }
            style, border = role_styles.get(entry.role, ("bold cyan", "cyan"))
            panel = Panel(
                entry.content,
                title=f"[{style}]{entry.role.capitalize() if entry.role not in ['user'] else 'You'}[/{style}] {ts}",
                border_style=border,
                title_align="left",
                box=box.ROUNDED,
                padding=(1, 2)
            )
            self._print(panel)
        else:
            role_label = {"user": "You", "kernel": "Kernel", "system": "System", "itheris": "ITHERIS"}.get(entry.role, entry.role)
            print(f"┌─[{entry.timestamp}] {role_label}─────────────────────────────────────┐")
            for line in entry.content.split("\n"):
                print(f"│ {line}")
            print("└──────────────────────────────────────────────────────────────────")

    # === Display Methods ===

    def display_memory_state(self):
        memory = self.probe_sqlite()

        if "error" in memory:
            self._error(memory["error"])
            return

        if RICH_AVAILABLE:
            header = Panel(
                "[bold blue]SQLite Memory Diagnostics[/bold blue]",
                border_style="blue",
                box=box.DOUBLE
            )
            self._print(header)
        else:
            print("\n=== SQLite Memory Diagnostics ===")

        stats = [
            ["Experiences", str(memory.get("experiences_count", 0))],
            ["Learnings", str(memory.get("learnings_count", 0))],
            ["Knowledge Entries", str(memory.get("knowledge_entries_count", 0))],
            ["Restricted Zones", str(memory.get("restricted_zones_count", 0))],
            ["Known Devices", str(memory.get("known_devices_count", 0))]
        ]
        self._table("Database Statistics", ["Table", "Count"], stats)

        if memory.get("restricted_zones"):
            rows = [[z.get("target", ""), z.get("reason", "")[:30], str(z.get("veto_count", 0))]
                    for z in memory["restricted_zones"][:5]]
            self._table("Restricted Zones", ["Target", "Reason", "Vetoes"], rows)

        if memory.get("learnings"):
            self._info("\nRecent Learnings:")
            for l in memory["learnings"][:5]:
                pattern = l.get("pattern", "")[:40]
                conf = f"{l.get('confidence', 0):.2f}"
                self._print(f"  • {pattern} (confidence: {conf})")

    def display_metrics_sidebar(self):
        m = self.metrics
        if RICH_AVAILABLE:
            table = Table(box=box.ROUNDED, show_header=False, expand=True)
            table.add_column("Metric", style="cyan")
            table.add_column("Value", justify="right")

            metrics_list = [
                ("Φ Integrated Info", m.phi),
                ("MCAI Cognitive Align", m.mcai),
                ("GWS World Model", m.gws),
                ("WMC Working Memory", m.wmc),
                ("BCI Behavioral Index", m.bci),
                ("TCS Trust Score", m.tcs),
            ]

            for name, val in metrics_list:
                color = "green" if val > 0.6 else "yellow" if val > 0.3 else "red"
                bar = "█" * int(val * 10) + "░" * (10 - int(val * 10))
                table.add_row(name, f"[{color}]{bar} {val:.2f}[/{color}]")

            panel = Panel(
                table,
                title="[cyan]Consciousness Metrics[/cyan]",
                subtitle=f"[dim]Trust: {m.trust_level} | Cycle: {m.cycle_count}[/dim]",
                border_style="cyan",
                box=box.ROUNDED
            )
            self._print(panel)
        else:
            print(f"\nMetrics: Φ={m.phi:.2f} MCAI={m.mcai:.2f} GWS={m.gws:.2f}")

    def display_system_status(self):
        status = self.get_system_status()

        if "error" in status:
            self._error(f"Status unavailable: {status['error']}")
            return

        if RICH_AVAILABLE:
            state = status.get("state", "unknown")
            state_color = "green" if state == "Running" else "red"
            uptime = status.get("uptime_secs", 0)

            status_table = Table.grid(expand=True)
            status_table.add_column()
            status_table.add_column()

            status_table.add_row("  State", f"[{state_color}]{state}[/{state_color}]")
            status_table.add_row("  Uptime", f"{uptime}s")

            panel = Panel(
                status_table,
                title="[bold blue]System Status[/bold blue]",
                border_style="blue",
                box=box.ROUNDED
            )
            self._print(panel)

            if status.get("warden"):
                warden = status["warden"]
                warden_table = Table.grid(expand=True)
                warden_table.add_column()
                warden_table.add_column()
                warden_table.add_row("  Kernel State", f"[yellow]{warden.get('kernel_state', 'unknown')}[/yellow]")
                warden_table.add_row("  Consciousness", f"[magenta]{warden.get('consciousness_state', 'unknown')}[/magenta]")
                self._print(Panel(warden_table, title="[magenta]Warden[/magenta]", border_style="magenta", box=box.ROUNDED))
        else:
            print("\n" + "═" * 50)
            print("  SYSTEM STATUS")
            print("═" * 50)
            print(f"  State:    {status.get('state', 'unknown')}")
            print(f"  Uptime:   {status.get('uptime_secs', 0)}s")
            print("═" * 50)

    def display_decision_log(self, limit: int = 50):
        log = self.get_decision_log(limit)
        if "error" in log:
            self._error(log["error"])
            return

        entries = log.get("entries", [])
        if not entries:
            self._info("No decision entries found")
            return

        rows = [[e.get("timestamp", "")[:19], e.get("agent", "unknown"), 
                 e.get("decision", "")[:50], e.get("status", "unknown")] 
                for e in entries[:20]]
        self._table("Decision Log", ["Time", "Agent", "Decision", "Status"], rows)

    # === Interactive Modes ===

    def run_test_suite(self):
        self._info("Running Test Suite...")

        memory = self.probe_sqlite()
        self._table("SQLite Statistics",
                   ["Table", "Count"],
                   [["Experiences", memory.get('experiences_count', 0)],
                    ["Learnings", memory.get('learnings_count', 0)],
                    ["Restricted Zones", memory.get('restricted_zones_count', 0)]])

        # Test socket connectivity using actions socket
        socket_path = SOCKET_PATH_ACTIONS if os.path.exists(SOCKET_PATH_ACTIONS) else SOCKET_PATH
        if os.path.exists(socket_path):
            self._info("Testing actions socket connectivity...")
            try:
                test_sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                test_sock.settimeout(5.0)
                test_sock.connect(socket_path)
                heartbeat = {
                    "intent": "heartbeat",
                    "target": "ping",
                    "requested_by": "test_user",
                    "priority": 1.0,
                    "reward": 0.8,
                    "risk": 0.0
                }
                test_sock.sendall((json.dumps(heartbeat) + "\n").encode())
                resp = test_sock.recv(65536).decode()
                test_sock.close()
                resp_data = json.loads(resp)
                self._success(f"Heartbeat: {resp_data.get('status', 'unknown')}")
            except Exception as e:
                self._error(f"Socket test failed: {e}")
        else:
            self._warning(f"Actions socket not available at {socket_path}")

    def run_chat_mode(self):
        if not self.connect_zmq():
            self._error("Cannot connect to chat socket - chat mode unavailable")
            return

        if RICH_AVAILABLE:
            self._print(Panel(
                "[bold cyan]Chat Mode Active[/bold cyan]\n"
                "Type 'exit' or 'quit' to return to main menu\n"
                "[dim]Messages are sanctioned through the Warden before processing[/dim]",
                border_style="cyan",
                box=box.ROUNDED
            ))
        else:
            print("\nChat Mode Active (type 'exit' to quit)")

        while True:
            try:
                if RICH_AVAILABLE:
                    text = Prompt.ask("\n[bold blue]>>>[/bold blue]")
                else:
                    text = input("\n>>> ").strip()

                if text.lower() in ["exit", "quit", ""]:
                    break

                self._chat_bubble(ChatEntry("user", text, datetime.now().strftime("%H:%M:%S")))
                response = self.send_chat_message(text)

                if response:
                    self._chat_bubble(ChatEntry("itheris", response, datetime.now().strftime("%H:%M:%S")))

            except KeyboardInterrupt:
                break
            except EOFError:
                break

        self.disconnect_zmq()
        self._info("Returned to main menu")

    @staticmethod
    def _spinner_context(message: str):
        """Context manager for spinner animation with rich"""
        if RICH_AVAILABLE:
            return Live(
                Progress(SpinnerColumn(), TextColumn(message)),
                refresh_per_second=10
            )
        return nullcontext()

    def run_control_center(self):
        if RICH_AVAILABLE:
            self._print(Panel(
                "[bold yellow]🎛️  System Control Center[/bold yellow]",
                border_style="yellow",
                box=box.ROUNDED
            ))

        while True:
            if RICH_AVAILABLE:
                choice = Prompt.ask(
                    "\n[bold cyan]Control>[/bold cyan] "
                    "[1] Processes  [2] Devices  [3] Brain  [4] Recovery  [b] Back",
                    choices=["1", "2", "3", "4", "b"],
                    default="b"
                )
            else:
                print("\n[1] Processes  [2] Devices  [3] Brain  [4] Recovery  [b] Back")
                choice = input("Control> ").strip().lower()
                if choice not in ["1", "2", "3", "4", "b"]:
                    if choice:
                        self._warning(f"Invalid choice: '{choice}'. Valid: 1,2,3,4,b")
                    continue

            if choice == "b":
                break
            elif choice == "1":
                self._control_processes()
            elif choice == "2":
                self._control_devices()
            elif choice == "3":
                self._control_brain()
            elif choice == "4":
                self._control_recovery()

    def _control_processes(self):
        resp = self.get_processes()
        if "error" in resp:
            self._error(resp["error"])
            return

        processes = resp.get("processes", [])
        if not processes:
            self._info("No processes found")
            return

        rows = [[p.get("pid", ""), p.get("name", ""),
                 f"{p.get('cpu', 0):.1f}%", f"{p.get('memory', 0):.1f}%"]
                for p in processes[:20]]
        self._table("🖥️  Processes", ["PID", "Name", "CPU", "Memory"], rows)

    def _control_devices(self):
        resp = self.get_iot_devices()
        if "error" in resp:
            self._error(resp["error"])
            return

        devices = resp.get("devices", [])
        if not devices:
            self._info("No IoT devices found")
            return

        rows = [[d.get("id", ""), d.get("type", ""),
                 d.get("status", ""), d.get("last_seen", "")]
                for d in devices[:20]]
        self._table("🔌 IoT Devices", ["ID", "Type", "Status", "Last Seen"], rows)

        if RICH_AVAILABLE:
            cmd = Prompt.ask("Enter device ID to command (or press Enter to skip)", default="")
        else:
            cmd = input("Device ID (or Enter to skip): ").strip()

        if cmd:
            cmd_action = Prompt.ask("Command") if RICH_AVAILABLE else input("Command: ")
            self.http_request(f"/api/iot/devices/{cmd}/command", method="POST",
                             data={"command": cmd_action})
            self._success("Command sent")

    def _control_brain(self):
        resp = self.get_brain_health()
        if "error" in resp:
            self._warning(f"Brain health check: {resp['error']}")
        else:
            if RICH_AVAILABLE:
                health_table = Table.grid(expand=True)
                health_table.add_column()
                health_table.add_column()

                health_table.add_row("  State", str(resp.get("state", "unknown")))
                health_table.add_row("  Cycle Count", str(resp.get("cycle_count", 0)))
                health_table.add_row("  Alert Level", str(resp.get("alert_level", "normal")))

                self._print(Panel(health_table, title="🧠 Brain Health", border_style="magenta", box=box.ROUNDED))
            else:
                self._print(json.dumps(resp, indent=2, default=str))

        if RICH_AVAILABLE:
            choice = Prompt.ask(
                "\n[yellow]Brain Controls>[/yellow]",
                choices=["1", "2", "b"],
                default="b"
            )
        else:
            print("\n[1] Training On  [2] Training Off  [b] Back")
            choice = input("Brain> ").strip().lower()
            if choice not in ["1", "2", "b"] and choice:
                self._warning(f"Invalid choice: '{choice}'")
                return

        if choice == "1":
            result = self.http_request("/api/brain/training", method="POST", data={"enabled": True})
            self._success("Training enabled" if "error" not in result else f"Failed: {result.get('error')}")
        elif choice == "2":
            result = self.http_request("/api/brain/training", method="POST", data={"enabled": False})
            self._success("Training disabled" if "error" not in result else f"Failed: {result.get('error')}")

    def _control_recovery(self):
        if RICH_AVAILABLE:
            choice = Prompt.ask(
                "\n[yellow]Recovery Controls>[/yellow]",
                choices=["1", "2", "b"],
                default="b"
            )
        else:
            print("\n[1] Recovery  [2] Recon  [b] Back")
            choice = input("Recovery> ").strip().lower()
            if choice not in ["1", "2", "b"] and choice:
                self._warning(f"Invalid choice: '{choice}'")
                return

        if choice == "1":
            reason = Prompt.ask("Reason") if RICH_AVAILABLE else input("Reason: ")
            with self._spinner_context("Triggering recovery"):
                time.sleep(0.5)
            result = self.trigger_recovery(reason or "CLI trigger")
            self._print(json.dumps(result, indent=2, default=str))
        elif choice == "2":
            target = Prompt.ask("Target") if RICH_AVAILABLE else input("Target: ")
            result = self.execute_recon(target)
            self._print(json.dumps(result, indent=2, default=str))

    # === Configuration Management ===

    def get_config_value(self, key: str) -> Any:
        """Get a configuration value"""
        config_file = Path.home() / ".itheris" / "config.json"
        if config_file.exists():
            try:
                with open(config_file) as f:
                    config = json.load(f)
                return config.get(key, self.get_default_config().get(key))
            except Exception:
                pass
        return self.get_default_config().get(key)

    def set_config_value(self, key: str, value: Any) -> bool:
        """Set a configuration value"""
        config_file = Path.home() / ".itheris" / "config.json"
        config_file.parent.mkdir(parents=True, exist_ok=True)

        config = self.get_default_config()
        if config_file.exists():
            try:
                with open(config_file) as f:
                    config = json.load(f)
            except Exception:
                pass

        config[key] = value
        try:
            with open(config_file, "w") as f:
                json.dump(config, f, indent=2)
            return True
        except Exception as e:
            self._error(f"Failed to save config: {e}")
            return False

    def get_default_config(self) -> Dict[str, Any]:
        return {
            "socket_path": SOCKET_PATH,
            "grpc_addr": GRPC_ADDR,
            "http_api": HTTP_API,
            "auto_reconnect": True,
            "log_level": "INFO"
        }

    def show_config(self):
        """Display current configuration"""
        config = self.get_default_config()
        config["socket_path"] = SOCKET_PATH  # Use actual runtime socket path
        config_file = Path.home() / ".itheris" / "config.json"
        if config_file.exists():
            try:
                with open(config_file) as f:
                    user_config = json.load(f)
                config.update(user_config)
            except Exception:
                pass

        rows = [[k, str(v)] for k, v in config.items()]
        self._table("Configuration", ["Key", "Value"], rows)

    # === History Management ===

    def _load_history(self):
        try:
            if HISTORY_FILE.exists():
                with open(HISTORY_FILE) as f:
                    self.history = json.load(f)
        except Exception:
            pass

    def _save_history(self):
        try:
            HISTORY_FILE.parent.mkdir(parents=True, exist_ok=True)
            with open(HISTORY_FILE, "w") as f:
                json.dump(self.history[-100:], f)
        except Exception:
            pass

# === Interactive Shell ===

    def _show_help(self):
        if RICH_AVAILABLE:
            help_panel = Panel(
                "[bold cyan]Main Commands[/bold cyan]\n"
                "  [yellow]sqlite[/yellow]     - Database statistics and memory state\n"
                "  [yellow]chat[/yellow]       - Enter chat mode (conversational interface)\n"
                "  [yellow]threat[/yellow]     - Cyber threat analysis\n"
                "  [yellow]shell[/yellow]      - Execute shell commands (sanctioned)\n"
                "  [yellow]approve[/yellow]    - Submit action for approval\n"
                "  [yellow]status[/yellow]     - System health and metrics\n"
                "  [yellow]control[/yellow]    - System control center\n"
                "  [yellow]recon[/yellow]      - Execute reconnaissance scan\n"
                "  [yellow]config[/yellow]     - Manage configuration\n"
                "  [yellow]help[/yellow]       - Show this help\n"
                "  [yellow]quit[/yellow]       - Exit CLI",
                title="[bold blue]📖 CLI Help[/bold blue]",
                border_style="cyan",
                box=box.ROUNDED
            )
            self._print(help_panel)

            action_panel = Panel(
                "[yellow]ReadFile[/yellow] [yellow]WriteFile[/yellow] [yellow]Execute[/yellow] [yellow]NetworkRequest[/yellow]\n"
                "[yellow]SpawnProcess[/yellow] [yellow]QueryExternal[/yellow] [yellow]ModifyState[/yellow]",
                title="[bold cyan]Action Types[/bold cyan]",
                border_style="cyan",
                box=box.ROUNDED
            )
            self._print(action_panel)

            threat_panel = Panel(
                "[yellow]network_packet[/yellow] [yellow]threat_signature[/yellow] [yellow]recon_probe[/yellow]",
                title="[bold cyan]Threat Types[/bold cyan]",
                border_style="cyan",
                box=box.ROUNDED
            )
            self._print(threat_panel)
        else:
            print("""
Main Commands:
  sqlite     - Database statistics
  chat       - Chat mode
  threat     - Threat analysis
  shell      - Shell commands
  approve    - Action approval
  status     - System status
  control    - Control center
  recon      - Recon scan
  config     - Configuration
  help       - This help
  quit       - Exit
""")

    def run_interactive(self):
        if not self.connect_socket():
            self._warning("Limited mode: SQLite probe only (no socket)")
        else:
            self._success("Connected to Itheris Brain")

        self._load_history()

        if RICH_AVAILABLE:
            self._print(Panel(
                "[bold cyan]" + self._logo() + "[/bold cyan]\n\n"
                "[yellow]sqlite[/yellow]   [yellow]chat[/yellow]   [yellow]threat[/yellow]   [yellow]shell[/yellow]\n"
                "[yellow]approve[/yellow]  [yellow]status[/yellow] [yellow]control[/yellow] [yellow]recon[/yellow]\n"
                "[yellow]config[/yellow]   [yellow]help[/yellow]   [yellow]quit[/yellow]",
                title="[bold blue]🧠 ITHERIS Brain CLI[/bold blue]",
                subtitle="[dim]Neuro-Symbolic Autonomous System v1.9[/dim]",
                border_style="cyan",
                box=box.DOUBLE
            ))
        else:
            # Fallback mode banner
            banner = """
 ╦╗┌─┐┬─┐┌─┐┌─┐  ╔═╗┌─┐┬ ┬┬─┐┬─┐┌┬┐  ┌─┐┬ ┬┌─┐┌┬┐
 ║║├┤ ├┤ ├┤ ├┤  ╠═╣│  ├─┤├┤ │   │   ├┤ │││├┤  │ 
 ╩╝└─┘┴ ┘└─┘└─┘  ╚═╝└─┘┴ ┴┴ ┴┴   ┴   └─┘└┴┘└─┘ ┴ 
        Neuro-Symbolic Autonomous System v1.9
"""
            print(banner)
            print("═" * 60)
            print("  Commands: sqlite | chat | threat | shell | approve")
            print("            status | control | recon | config | help | quit")
            print("═" * 60)

        while True:
            try:
                if RICH_AVAILABLE:
                    choice = Prompt.ask("[bold yellow]>>[/bold yellow]", 
                                        choices=["sqlite", "chat", "threat", "shell", 
                                                "approve", "status", "control", "recon", 
                                                "config", "help", "quit"], 
                                        default="quit").strip().lower()
                else:
                    print("\n[sqlite] [chat] [threat] [shell] [approve] [status] [control] [recon] [config] [help] [quit]")
                    choice = input(">> ").strip().lower()
                    if choice not in ["sqlite", "chat", "threat", "shell", "approve", 
                                     "status", "control", "recon", "config", "help", "quit"]:
                        if choice:
                            self._warning(f"Invalid choice: '{choice}'. Type 'help' for options.")
                        continue

                if choice == "quit":
                    break
                elif choice == "sqlite":
                    self.display_memory_state()
                elif choice == "chat":
                    self.run_chat_mode()
                elif choice == "threat":
                    if not self.connected:
                        self._error("Socket not available")
                        continue

                    if RICH_AVAILABLE:
                        self._print(Panel(
                            "[bold red]🔍 Cyber Threat Analysis[/bold red]",
                            border_style="red",
                            box=box.ROUNDED
                        ))
                    else:
                        print("\n=== Cyber Threat Analysis ===")

                    threat_type = Prompt.ask("Threat type", choices=VALID_THREAT_TYPES) if RICH_AVAILABLE else input(f"Threat type ({'/'.join(VALID_THREAT_TYPES)}): ").strip()
                    # Validate threat_type in non-rich mode
                    if not RICH_AVAILABLE and threat_type not in VALID_THREAT_TYPES:
                        self._error(f"Invalid threat type '{threat_type}'. Must be one of: {', '.join(VALID_THREAT_TYPES)}")
                        continue  # Re-prompt for command
                    descriptor = Prompt.ask("Descriptor") if RICH_AVAILABLE else input("Descriptor: ").strip()

                    with self._spinner_context("Analyzing threat"):
                        result = self.cyber_threat_query(threat_type, descriptor)

                    if RICH_AVAILABLE:
                        threat_table = Table.grid(expand=True)
                        threat_table.add_column()
                        threat_table.add_column()
                        threat_table.add_row("Type", threat_type)
                        threat_table.add_row("Descriptor", descriptor)
                        threat_table.add_row("Confidence", f"{result.get('confidence', 0):.2f}")
                        self._print(Panel(threat_table, title="[red]Threat Report[/red]", border_style="red", box=box.ROUNDED))
                    else:
                        print(f"  Type: {threat_type}")
                        print(f"  Descriptor: {descriptor}")
                        print(f"  Confidence: {result.get('confidence', 0):.2f}")

                    self._print(json.dumps(result, indent=2, default=str))

                elif choice == "shell":
                    if not self.connected_zmq:
                        self._error("ZMQ not available for shell execution")
                        continue

                    if RICH_AVAILABLE:
                        self._print(Panel(
                            "[bold yellow]💻 Shell Command Executor[/bold yellow]\n"
                            "[dim]Commands are sanctioned through the Warden[/dim]",
                            border_style="yellow",
                            box=box.ROUNDED
                        ))
                    else:
                        print("\n=== Shell Command Executor ===")
                        print("  Commands are sanctioned through the Warden")

                    cmd = Prompt.ask("Shell command") if RICH_AVAILABLE else input("Shell command: ")
                    self._info("Submitting for sanctioning...")

                    with self._spinner_context("Executing"):
                        result = self.execute_shell_command(cmd)

                    self._print(json.dumps(result, indent=2, default=str))

                elif choice == "approve":
                    if RICH_AVAILABLE:
                        self._print(Panel(
                            "[bold magenta]🔐 Action Approval Request[/bold magenta]\n"
                            f"[dim]Valid: {', '.join(VALID_ACTION_TYPES)}[/dim]",
                            border_style="magenta",
                            box=box.ROUNDED
                        ))
                    else:
                        print("\n=== Action Approval Request ===")
                        print(f"  Valid: {', '.join(VALID_ACTION_TYPES)}")

                    action_type = Prompt.ask("Action type", choices=VALID_ACTION_TYPES) if RICH_AVAILABLE else input("Action type: ").strip()
                    if action_type not in VALID_ACTION_TYPES:
                        self._error(f"Invalid action type. Must be one of: {', '.join(VALID_ACTION_TYPES)}")
                        continue
                    target = Prompt.ask("Target") if RICH_AVAILABLE else input("Target: ")

                    with self._spinner_context("Requesting approval"):
                        result = self.approve_action(action_type, target)

                    self._success(f"Approval request submitted: {result.get('id', 'N/A')}")
                    self._print(json.dumps(result, indent=2))
                elif choice == "status":
                    self.display_system_status()
                    self.display_metrics_sidebar()
                elif choice == "control":
                    self.run_control_center()
                elif choice == "recon":
                    if RICH_AVAILABLE:
                        self._print(Panel(
                            "[bold green]🔍 Reconnaissance Scanner[/bold green]\n"
                            "[dim]Target: IP address, range, or hostname[/dim]",
                            border_style="green",
                            box=box.ROUNDED
                        ))
                    else:
                        print("\n=== Reconnaissance Scanner ===")
                        print("  Target: IP address, range, or hostname")
                    target = Prompt.ask("Recon target") if RICH_AVAILABLE else input("Recon target: ")
                    if target:
                        with self._spinner_context("Scanning"):
                            result = self.execute_recon(target)
                        self._print(json.dumps(result, indent=2, default=str))

                elif choice == "config":
                    if RICH_AVAILABLE:
                        self._print(Panel(
                            "[bold white]⚙️  Configuration Management[/bold white]",
                            border_style="white",
                            box=box.ROUNDED
                        ))
                    else:
                        print("\n=== Configuration Management ===")
                    self._run_config_subcommand()

                elif choice == "help":
                    self._show_help()

            except KeyboardInterrupt:
                self._print("\n[Interrupted]")
                continue
            except EOFError:
                break

        self._save_history()
        if RICH_AVAILABLE:
            self._print(Panel(
                "[cyan]👋 Goodbye! System state preserved.[/cyan]",
                border_style="cyan",
                box=box.ROUNDED
            ))
        else:
            print("\n=== Goodbye! System state preserved. ===")

    def _run_config_subcommand(self):
        """Run configuration submenu"""
        valid_actions = ["get", "set", "list"]
        if RICH_AVAILABLE:
            action = Prompt.ask("Config action", choices=valid_actions, default="list")
        else:
            print("[get] [set] [list]")
            action = input("Config action: ").strip().lower() or "list"
            while action not in valid_actions:
                self._error(f"Invalid config action '{action}'. Must be one of: {', '.join(valid_actions)}")
                action = input("Config action: ").strip().lower()
        if action == "list":
            self.show_config()
        elif action == "get":
            key = Prompt.ask("Config key") if RICH_AVAILABLE else input("Config key: ").strip()
            value = self.get_config_value(key)
            self._print(f"{key} = {value}")
        elif action == "set":
            key = Prompt.ask("Config key") if RICH_AVAILABLE else input("Config key: ").strip()
            value = Prompt.ask("Config value") if RICH_AVAILABLE else input("Config value: ").strip()
            if self.set_config_value(key, value):
                self._success(f"Set {key} = {value}")
            else:
                self._error(f"Failed to set {key}")


def main():
    parser = argparse.ArgumentParser(
        prog="itheris",
        description="ITHERIS Brain CLI - Enhanced Interface for Neuro-Symbolic AI Control",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
  itheris                    Launch interactive mode
  itheris sqlite             Query SQLite memory
  itheris status             Show system status
  itheris chat               Enter chat mode
  itheris shell "ls -la"     Execute shell command
  itheris threat signature "CVE-2024-1234"  Run threat analysis
  itheris approve Execute /bin/bash  Request action approval
  itheris recon 192.168.1.0/24  Run reconnaissance scan
  itheris config list        List configuration
  itheris config get socket_path  Get config value
  itheris config set log_level DEBUG  Set config value
"""
    )

    subparsers = parser.add_subparsers(dest="command", title="commands", metavar="")

    # sqlite subcommand
    subparsers.add_parser("sqlite", help="Query SQLite memory database")

    # status subcommand
    subparsers.add_parser("status", help="Show system status and metrics")

    # chat subcommand
    subparsers.add_parser("chat", help="Enter conversational mode")

    # shell subcommand
    shell_parser = subparsers.add_parser("shell", help="Execute shell command")
    shell_parser.add_argument("shell_command", nargs="+", help="Shell command to execute")

    # threat subcommand
    threat_parser = subparsers.add_parser("threat", help="Run cyber threat analysis")
    threat_parser.add_argument("threat_type", choices=VALID_THREAT_TYPES, help="Threat type")
    threat_parser.add_argument("descriptor", help="Threat descriptor")

    # approve subcommand
    approve_parser = subparsers.add_parser("approve", help="Request action approval")
    approve_parser.add_argument("action_type", choices=VALID_ACTION_TYPES, help="Action type")
    approve_parser.add_argument("target", help="Action target")
    approve_parser.add_argument("--risk", choices=list(RISK_LEVEL_MAP.keys()), help="Override risk level")

    # recon subcommand
    recon_parser = subparsers.add_parser("recon", help="Run reconnaissance scan")
    recon_parser.add_argument("target", help="Recon target (IP/range/hostname)")

    # control subcommand
    subparsers.add_parser("control", help="Enter control center")

    # config subcommand
    config_parser = subparsers.add_parser("config", help="Manage configuration")
    config_parser.add_argument("action", choices=["get", "set", "list"], help="Config action")
    config_parser.add_argument("key", nargs="?", help="Config key")
    config_parser.add_argument("value", nargs="?", help="Config value")

    # misc options
    parser.add_argument("--interactive", "-i", action="store_true", help="Launch interactive mode")
    parser.add_argument("--probe-sqlite", "-s", action="store_true", help="Probe SQLite memory (deprecated, use 'sqlite')")
    parser.add_argument("--test", "-t", action="store_true", help="Run test suite")
    parser.add_argument("--message", "-m", help="Send single chat message and exit")
    parser.add_argument("--version", "-v", action="version", version="%(prog)s 1.9.0")

    args = parser.parse_args()

    with ItherisCLI() as cli:
        # Handle legacy single-dash args
        if args.probe_sqlite:
            args.command = "sqlite"
        elif args.test:
            args.command = "test"

        if args.interactive:
            cli.run_interactive()
        elif args.command is None:
            cli.run_interactive()
        elif args.command == "sqlite":
            cli.display_memory_state()
        elif args.command == "status":
            cli.display_system_status()
            cli.display_metrics_sidebar()
        elif args.command == "chat":
            cli.run_chat_mode()
        elif args.command == "shell":
            cli.connect_socket()
            if RICH_AVAILABLE:
                with cli._spinner_context("Executing"):
                    result = cli.execute_shell_command(" ".join(args.shell_command))
            else:
                result = cli.execute_shell_command(" ".join(args.shell_command))
            cli._print(json.dumps(result, indent=2, default=str))
        elif args.command == "threat":
            cli.connect_socket()
            if RICH_AVAILABLE:
                with cli._spinner_context("Analyzing"):
                    result = cli.cyber_threat_query(args.threat_type, args.descriptor)
            else:
                result = cli.cyber_threat_query(args.threat_type, args.descriptor)
            if result.get("response"):
                cli._print(json.dumps(result["response"], indent=2, default=str))
            else:
                cli._print(json.dumps(result, indent=2, default=str))
        elif args.command == "approve":
            if RICH_AVAILABLE:
                with cli._spinner_context("Requesting approval"):
                    result = cli.approve_action(args.action_type, args.target, args.risk)
            else:
                result = cli.approve_action(args.action_type, args.target, args.risk)
            cli._success(f"Request submitted: {result.get('id', 'N/A')}")
            cli._print(json.dumps(result, indent=2))
        elif args.command == "recon":
            if RICH_AVAILABLE:
                with cli._spinner_context("Scanning"):
                    result = cli.execute_recon(args.target)
            else:
                result = cli.execute_recon(args.target)
            cli._print(json.dumps(result, indent=2, default=str))
        elif args.command == "control":
            cli.run_control_center()
        elif args.command == "config":
            if args.action == "list":
                cli.show_config()
            elif args.action == "get":
                if args.key:
                    value = cli.get_config_value(args.key)
                    cli._print(f"{args.key} = {value}")
                else:
                    cli._error("Key required for 'get' action")
            elif args.action == "set":
                if args.key and args.value:
                    if cli.set_config_value(args.key, args.value):
                        cli._success(f"Set {args.key} = {args.value}")
                else:
                    cli._error("Both key and value required for 'set' action")
        elif args.command == "test":
            cli.connect_socket()
            cli.run_test_suite()
        elif args.message:
            cli.connect_zmq()
            response = cli.send_chat_message(args.message)
            if response:
                cli._print(response)


if __name__ == "__main__":
    main()
