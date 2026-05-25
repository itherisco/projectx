#!/usr/bin/env python3
"""
Itheris Brain CLI - Advanced Interactive Interface
Uses BrainRequest format for socket communication: {"intent": "string", "target": "string", "params": object}
"""

import socket
import json
import os
import sys
import sqlite3
import argparse
import readline
from datetime import datetime, timezone
from pathlib import Path
from typing import Optional, Dict, Any, List

try:
    from rich.console import Console
    from rich.table import Table
    from rich.panel import Panel
    from rich.prompt import Prompt
    RICH_AVAILABLE = True
except ImportError:
    RICH_AVAILABLE = False

SOCKET_BASE = os.environ.get("ITHERIS_SOCKET_BASE", "/run/itheris")
SOCKET_PATH = os.environ.get("ITHERIS_SOCKET_PATH", os.path.join(SOCKET_BASE, "itheris_actions.sock"))
if not os.path.exists(SOCKET_PATH):
    SOCKET_PATH = "/tmp/itheris/itheris.sock"
SQLITE_PATH = Path.home() / ".itheris" / "data" / "itheris_memory.db"
HTTP_API = os.environ.get("ITHERIS_HTTP_API", "http://localhost:8080")
HISTORY_FILE = Path.home() / ".itheris" / "cli_history"

# Must match Rust backend ActionType enum values
VALID_ACTION_TYPES = ["ReadFile", "WriteFile", "Execute", "NetworkRequest",
                      "SpawnProcess", "QueryExternal", "ModifyState"]

console = Console() if RICH_AVAILABLE else None


class ItherisCLI:
    def __init__(self):
        self.sock: Optional[socket.socket] = None
        self.connected = False
        self.history: List[str] = []

    def connect_socket(self, timeout: float = 5.0) -> bool:
        if not os.path.exists(SOCKET_PATH):
            self._error(f"Socket not found: {SOCKET_PATH}")
            return False
        try:
            self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            self.sock.settimeout(timeout)
            self.sock.connect(SOCKET_PATH)
            self.connected = True
            return True
        except Exception as e:
            self._error(f"Connection failed: {e}")
            self.disconnect()
            return False

    def disconnect(self):
        if self.sock is not None:
            try:
                self.sock.close()
            except Exception:
                pass
            self.sock = None
            self.connected = False

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_val, exc_tb):
        self.disconnect()
        return False

    def send_query(self, intent: str, target: str, params: Optional[Dict] = None) -> Dict[str, Any]:
        if not self.sock:
            return {"error": "Not connected to socket"}

        message = {
            "intent": intent,
            "target": target,
            "params": params,
            "requested_by": "JuliaBrain_Socket"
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

    def cyber_threat_query(self, threat_type: str, descriptor: str) -> Dict[str, Any]:
        """Query the brain for cyber threat analysis."""
        params = {"threat_type": threat_type, "descriptor": descriptor}
        response = self.send_query("user_message", "threat_query", params)
        result = response.get("result") or {}

        return {
            "threat_type": threat_type, "descriptor": descriptor, "response": response,
            "brain_reasoning": result.get("reasoning", "N/A") if isinstance(result, dict) else "N/A",
            "confidence": result.get("confidence", 0.0) if isinstance(result, dict) else 0.0,
        }

    def execute_shell_command(self, command: str) -> Dict[str, Any]:
        """Execute a shell command via the IPC socket."""
        return self.send_query("execute", command)

    def approve_action(self, action_type: str, target: str) -> Dict[str, Any]:
        request_id = datetime.now(timezone.utc).strftime("%Y%m%d%H%M%S%f")

        data = {
            "id": request_id,
            "action_type": action_type,
            "target": target,
            "risk_level": "Low",
            "requested_by": "JuliaBrain_Socket",
            "timestamp": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
        }
        return self.http_request("/api/approve", method="POST", data=data)

    def _print(self, *args, **kwargs):
        if RICH_AVAILABLE:
            console.print(*args, **kwargs)
        else:
            print(*args, **kwargs)

    def _error(self, msg: str):
        if RICH_AVAILABLE:
            self._print(f"[red]✗[/red] {msg}")
        else:
            print(f"[ERROR] {msg}")

    def _success(self, msg: str):
        if RICH_AVAILABLE:
            self._print(f"[green]✓[/green] {msg}")
        else:
            print(f"[OK] {msg}")

    def _info(self, msg: str):
        if RICH_AVAILABLE:
            self._print(f"[cyan]ℹ[/cyan] {msg}")
        else:
            print(f"[INFO] {msg}")

    def display_memory_state(self):
        memory = self.probe_sqlite()
        if RICH_AVAILABLE:
            self._print(Panel("[bold blue]SQLite Memory State[/bold blue]", expand=False))

        stats = [
            ["Experiences", memory.get("experiences_count", 0)],
            ["Learnings", memory.get("learnings_count", 0)],
            ["Knowledge Entries", memory.get("knowledge_entries_count", 0)],
            ["Restricted Zones", memory.get("restricted_zones_count", 0)],
            ["Known Devices", memory.get("known_devices_count", 0)]
        ]
        self._table("Database Statistics", ["Table", "Count"], stats)

    def _table(self, title: str, columns: List[str], rows: List[List]):
        if RICH_AVAILABLE:
            table = Table(title=title)
            for col in columns:
                table.add_column(col)
            for row in rows:
                table.add_row(*[str(v) for v in row])
            self._print(table)
        else:
            print(f"\n=== {title} ===")
            for i, row in enumerate(rows):
                print(" | ".join(str(v) for v in row))

    def display_system_status(self):
        status = self.http_request("/api/status")

        if "error" in status:
            self._error(f"Status unavailable: {status['error']}")
            return

        if RICH_AVAILABLE:
            status_color = "green" if status.get("state") == "Running" else "red"
            state_val = status.get('state')
            uptime_val = status.get('uptime_secs', 0)
            self._print(Panel(f"[bold]System Status[/bold]\n"
                              f"State: [{status_color}]{state_val}[/{status_color}]\n"
                              f"Uptime: {uptime_val}s",
                              title="ITHES Brain Status"))
        else:
            print(f"\nSystem Status: {status.get('state')}")
            print(f"Uptime: {status.get('uptime_secs', 0)}s")

    def run_interactive(self):
        if not self.connect_socket():
            self._error("Limited mode: SQLite probe only (no socket)")
        else:
            self._success("Connected to Itheris Brain")

        self._load_history()

        self._print("\n" + "=" * 60)
        self._print("  [bold cyan]ITHERIS Brain CLI - Advanced Interface[/bold cyan]")
        self._print("=" * 60)

        while True:
            try:
                self._print()
                if RICH_AVAILABLE:
                    choice = Prompt.ask("[bold yellow]>>[/bold yellow] [1] SQLite  [2] Threat  [3] Shell  [4] Approve  [5] Status  [6] Test  [h] Help  [q] Quit",
                                       choices=["1", "2", "3", "4", "5", "6", "h", "q"], default="q")
                else:
                    print("\n[1] SQLite  [2] Threat  [3] Shell  [4] Approve  [5] Status  [6] Test  [h] Help  [q] Quit")
                    choice = input(">> ").strip().lower()

                self.history.append(choice)

                if choice == "q":
                    break
                elif choice == "1":
                    self.display_memory_state()
                elif choice == "2":
                    if not self.connected:
                        self._error("Socket not available")
                        continue
                    threat_type = Prompt.ask("Threat type", choices=["network_packet", "threat_signature", "recon_probe"])
                    descriptor = Prompt.ask("Descriptor")
                    result = self.cyber_threat_query(threat_type, descriptor)
                    self._print(json.dumps(result, indent=2, default=str))
                elif choice == "3":
                    if not self.connected:
                        self._error("Socket not available")
                        continue
                    cmd = Prompt.ask("Shell command") if RICH_AVAILABLE else input("Shell command: ")
                    self._info("Submitting for sanctioning...")
                    result = self.execute_shell_command(cmd)
                    self._print(json.dumps(result, indent=2, default=str))
                elif choice == "4":
                    print(f"\nValid Action Types: {', '.join(VALID_ACTION_TYPES)}")
                    action_type = Prompt.ask("Action type") if RICH_AVAILABLE else input("Action type: ").strip()
                    if action_type not in VALID_ACTION_TYPES:
                        self._error(f"Invalid action type. Must be one of: {', '.join(VALID_ACTION_TYPES)}")
                        continue
                    target = Prompt.ask("Target") if RICH_AVAILABLE else input("Target: ")
                    result = self.approve_action(action_type, target)
                    self._print(json.dumps(result, indent=2))
                elif choice == "5":
                    self.display_system_status()
                elif choice == "6":
                    self.run_test_suite()
                elif choice == "h":
                    self._show_help()

            except KeyboardInterrupt:
                self._print("\n[Interrupted]")
                continue
            except EOFError:
                break

        self._save_history()
        self._print("\n[Goodbye]")

    def _show_help(self):
        help_text = """
[bold]Itheris Brain CLI Help[/bold]

[b]1. SQLite Memory State[/b]
  View database statistics, recent experiences, and learnings.

[b]2. Threat Query[/b]
  Analyze cybersecurity threats (network_packet, threat_signature, recon_probe).

[b]3. Execute Shell Command[/b]
  Run shell commands via execute intent. Target is the command string.

[b]4. Approve Action[/b]
  Submit actions for approval via HTTP API.

[b]5. System Status[/b]
  Check system health and warden status.

[b]6. Test Suite[/b]
  Run automated tests against the brain.

Valid Action Types: ReadFile, WriteFile, Execute, NetworkRequest, SpawnProcess, QueryExternal, ModifyState
"""
        if RICH_AVAILABLE:
            self._print(Panel(help_text, title="Help", border_style="cyan"))
        else:
            print(help_text)

    def _load_history(self):
        try:
            if HISTORY_FILE.exists():
                with open(HISTORY_FILE) as f:
                    self.history = json.load(f)
        except:
            pass

    def _save_history(self):
        try:
            HISTORY_FILE.parent.mkdir(parents=True, exist_ok=True)
            with open(HISTORY_FILE, "w") as f:
                json.dump(self.history[-100:], f)
        except:
            pass

    def run_test_suite(self):
        self._print("\n[bold]Running Test Suite...[/bold]")

        memory = self.probe_sqlite()
        self._table("SQLite Statistics",
                   ["Table", "Count"],
                   [["Experiences", memory.get('experiences_count', 0)],
                    ["Learnings", memory.get('learnings_count', 0)],
                    ["Restricted Zones", memory.get('restricted_zones_count', 0)]])

        if self.connected:
            self._info("Testing socket connectivity...")
            resp = self.send_query("heartbeat", "ping")
            self._success(f"Heartbeat: {resp.get('status', 'unknown')}")


def send_command_to_warden(payload, timeout: float = 5.0):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        try:
            s.settimeout(timeout)
            s.connect(SOCKET_PATH)
            s.sendall((json.dumps(payload) + "\n").encode('utf-8'))
            response = s.recv(65536).decode('utf-8')
            return json.loads(response)
        except Exception as e:
            return {"error": str(e)}


def send_action(intent: str, target: str, params: Optional[Dict] = None, timeout: float = 5.0) -> Dict[str, Any]:
    """Send an action to the Itheris Brain using context manager pattern for proper socket cleanup."""
    message = {
        "intent": intent,
        "target": target,
        "params": params,
        "requested_by": "JuliaBrain_Socket"
    }
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        try:
            s.settimeout(timeout)
            s.connect(SOCKET_PATH)
            s.sendall((json.dumps(message) + "\n").encode('utf-8'))
            response = s.recv(65536).decode('utf-8')
            return json.loads(response)
        except Exception as e:
            return {"error": str(e), "intent": intent}


def main():
    parser = argparse.ArgumentParser(description="Itheris Brain CLI Client - Advanced Interface")
    parser.add_argument("--interactive", "-i", action="store_true", help="Launch interactive mode")
    parser.add_argument("--probe-sqlite", "-s", action="store_true", help="Probe SQLite memory")
    parser.add_argument("--test", "-t", action="store_true", help="Run test suite")
    parser.add_argument("--shell", nargs=1, metavar="CMD", help="Execute shell command")
    parser.add_argument("--threat-query", "-q", nargs=2, metavar=("TYPE", "DESC"), help="Run threat query")
    parser.add_argument("--approve", nargs=2, metavar=("ACTION", "TARGET"), help="Approve action")
    parser.add_argument("--status", action="store_true", help="Show system status")

    args = parser.parse_args()

    with ItherisCLI() as cli:
        if len(sys.argv) == 1:
            cli.run_interactive()
            return

        if args.interactive:
            cli.run_interactive()
        elif args.probe_sqlite:
            memory = cli.probe_sqlite()
            cli._print(json.dumps(memory, indent=2, default=str))
        elif args.test:
            cli.connect_socket()
            cli.run_test_suite()
        elif args.shell:
            cli.connect_socket()
            result = cli.execute_shell_command(args.shell[0])
            cli._print(json.dumps(result, indent=2, default=str))
        elif args.threat_query:
            cli.connect_socket()
            result = cli.cyber_threat_query(args.threat_query[0], args.threat_query[1])
            cli._print(json.dumps(result, indent=2, default=str))
        elif args.approve:
            if args.approve[0] not in VALID_ACTION_TYPES:
                print(f"[ERROR] Invalid action type. Must be one of: {', '.join(VALID_ACTION_TYPES)}")
                sys.exit(1)
            result = cli.approve_action(args.approve[0], args.approve[1])
            cli._print(json.dumps(result, indent=2))
        elif args.status:
            cli.display_system_status()


if __name__ == "__main__":
    main()
