#!/usr/bin/env python3
"""
ITHERIS COMMAND CENTER v4.0 - Unified Dashboard

A unified command center for the ITHERIS sovereign AI system featuring:
- Single-pane-of-glass interface
- Live statistics integrated with chat
- Modern cyberpunk aesthetic
- Real-time consciousness metrics
- Full system control panels

Requirements:
    pip install customtkinter pyzmq requests psutil

Author: ITHERIS Architecture Team
Version: 4.0.0
"""

import customtkinter as ctk
import zmq
import json
import threading
import uuid
from datetime import datetime
from dataclasses import dataclass
from typing import Optional, Dict, List, Any, Callable
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

try:
    from api_client import ItherisAPIClient, APIResponse, get_api_client
    API_CLIENT_AVAILABLE = True
except ImportError:
    API_CLIENT_AVAILABLE = False
    print("[GUI] API client not available")

try:
    import psutil
    PSUTIL_AVAILABLE = True
except ImportError:
    PSUTIL_AVAILABLE = False

ctk.set_appearance_mode("dark")
ctk.set_default_color_theme("blue")

CHAT_PORT = int(os.environ.get("ITHERIS_CHAT_PORT", "5557"))
METRICS_PORT = int(os.environ.get("ITHERIS_METRICS_PORT", "5558"))
DAEMON_HTTP_PORT = int(os.environ.get("ITHERIS_HTTP_PORT", "8080"))

COLORS = {
    "bg_primary": "#0d1117",
    "bg_secondary": "#161b22",
    "bg_tertiary": "#21262d",
    "bg_card": "#30363d",
    "border": "#484f58",
    "text_primary": "#e6edf3",
    "text_muted": "#8b949e",
    "accent_purple": "#a371f7",
    "accent_teal": "#3fb950",
    "accent_amber": "#d29922",
    "accent_red": "#f85149",
    "accent_blue": "#58a6ff",
    "accent_cyan": "#39c5cf",
    "success": "#238636",
    "warning": "#9e6a03",
    "danger": "#da3633",
}


@dataclass
class ChatEntry:
    role: str
    content: str
    timestamp: str
    metadata: dict = None
    
    def __post_init__(self):
        if self.metadata is None:
            self.metadata = {}


class ITHERISZMQClient:
    """Enhanced ZMQ client for daemon communication"""
    
    def __init__(self, host="localhost"):
        self.ctx = zmq.Context()
        self.session = str(uuid.uuid4())[:8]
        self.dealer = self.ctx.socket(zmq.DEALER)
        self.dealer.setsockopt(zmq.IDENTITY, self.session.encode())
        self.sub = self.ctx.socket(zmq.SUB)
        
        self.dealer.connect(f"tcp://{host}:{CHAT_PORT}")
        self.sub.connect(f"tcp://{host}:{METRICS_PORT}")
        self.sub.setsockopt_string(zmq.SUBSCRIBE, "")
        
        self.on_response: Optional[Callable] = None
        self.on_approval: Optional[Callable] = None
        self.on_metrics: Optional[Callable] = None
        self.on_error: Optional[Callable] = None
        
        self._running = True
        self._lock = threading.Lock()
        
        threading.Thread(target=self._recv_loop, daemon=True).start()
        threading.Thread(target=self._metrics_loop, daemon=True).start()
    
    def send(self, content: str, msg_type: str = "chat_message") -> str:
        msg_id = str(uuid.uuid4())[:12]
        payload = json.dumps({
            "type": msg_type,
            "session_id": self.session,
            "message_id": msg_id,
            "content": content,
        })
        with self._lock:
            self.dealer.send_string(payload)
        return msg_id
    
    def approve(self, proposal_id: str, approved: bool):
        payload = json.dumps({
            "type": "approval_response",
            "session_id": self.session,
            "message_id": str(uuid.uuid4()),
            "content": json.dumps({
                "proposal_id": proposal_id,
                "approved": approved,
            }),
        })
        with self._lock:
            self.dealer.send_string(payload)
    
    def _recv_loop(self):
        poller = zmq.Poller()
        poller.register(self.dealer, zmq.POLLIN)
        while self._running:
            try:
                events = dict(poller.poll(timeout=500))
                if self.dealer not in events:
                    continue
                raw = self.dealer.recv_string()
                data = json.loads(raw)
                t = data.get("type")
                
                if t == "response" and self.on_response:
                    self.on_response(data)
                elif t == "approval_request" and self.on_approval:
                    self.on_approval(data)
                elif t == "error" and self.on_error:
                    self.on_error(data)
            except Exception as e:
                if self._running:
                    print(f"[recv error] {e}")
    
    def _metrics_loop(self):
        poller = zmq.Poller()
        poller.register(self.sub, zmq.POLLIN)
        while self._running:
            try:
                events = dict(poller.poll(timeout=500))
                if self.sub not in events:
                    continue
                raw = self.sub.recv_string()
                data = json.loads(raw)
                if data.get("type") == "metrics" and self.on_metrics:
                    self.on_metrics(data)
            except Exception as e:
                if self._running:
                    print(f"[metrics error] {e}")
    
    def stop(self):
        self._running = False
        self.dealer.close()
        self.sub.close()
        self.ctx.term()


class LiveStatsPanel(ctk.CTkFrame):
    """Live statistics panel integrated with chat"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_secondary"], **kwargs)
        self.pack_propagate(False)
        self.height = 120
        
        self.metrics = {
            "phi": 0.0, "mcai": 0.0, "gws": 0.0,
            "wmc": 0.0, "bci": 0.0, "tcs": 0.0,
            "trust_level": "TRUST_LIMITED", "cycle_count": 0
        }
        
        self._build_ui()
    
    def _build_ui(self):
        metrics_grid = ctk.CTkFrame(self, fg_color="transparent")
        metrics_grid.pack(fill="both", expand=True, padx=10, pady=5)
        
        self.metric_widgets = {}
        metric_configs = [
            ("cpu", "CPU%", 0, 0, COLORS["accent_teal"]),
            ("mem", "MEM%", 0, 1, COLORS["accent_blue"]),
            ("phi", "Φ", 0, 2, COLORS["accent_purple"]),
            ("gws", "GWS", 0, 3, COLORS["accent_cyan"]),
            ("tcs", "TCS", 0, 4, COLORS["accent_amber"]),
        ]
        
        for key, label, row, col, color in metric_configs:
            frame = ctk.CTkFrame(metrics_grid, fg_color=COLORS["bg_tertiary"], corner_radius=8)
            frame.grid(row=row, column=col, padx=5, pady=5, sticky="nsew")
            
            ctk.CTkLabel(
                frame, text=label, font=("Inter", 9), text_color=COLORS["text_muted"]
            ).pack(pady=(5, 0))
            
            value = ctk.CTkLabel(frame, text="0.00", font=("Inter", 16, "bold"), text_color=color)
            value.pack(pady=(0, 5))
            
            self.metric_widgets[key] = value
            metrics_grid.grid_columnconfigure(col, weight=1)
        
        info_frame = ctk.CTkFrame(self, fg_color="transparent")
        info_frame.pack(fill="x", padx=15, pady=(0, 10))
        
        self.trust_label = ctk.CTkLabel(
            info_frame, text="Trust Level: T:2", font=("Inter", 10),
            text_color=COLORS["accent_teal"]
        )
        self.trust_label.pack(side="left")
        
        self.cycle_label = ctk.CTkLabel(
            info_frame, text="Cycle: 0", font=("Inter", 10),
            text_color=COLORS["text_muted"]
        )
        self.cycle_label.pack(side="right")
    
    def update_metrics(self, data: dict):
        self.metrics.update(data)
        
        self.metric_widgets["cpu"].configure(text=f"{data.get('cpu', 0):.0f}%")
        self.metric_widgets["mem"].configure(text=f"{data.get('mem', 0):.0f}%")
        self.metric_widgets["phi"].configure(text=f"{data.get('phi', 0):.2f}")
        self.metric_widgets["gws"].configure(text=f"{data.get('gws', 0):.2f}")
        self.metric_widgets["tcs"].configure(text=f"{data.get('tcs', 0):.2f}")
        
        tl = data.get("trust_level", "TRUST_LIMITED")
        if "_" in tl:
            num_part = tl.split("_")[-1]
            try:
                tl_num = int(num_part)
            except ValueError:
                tl_num = 2
        else:
            tl_num = 2
        self.trust_label.configure(text=f"Trust Level: T:{tl_num}")
        self.cycle_label.configure(text=f"Cycle: {data.get('cycle_count', 0):,}")


class NavSidebar(ctk.CTkFrame):
    """Compact navigation sidebar"""
    
    def __init__(self, parent, on_navigate: Callable[[str], None], **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_secondary"], width=60, **kwargs)
        self.pack_propagate(False)
        self.on_navigate = on_navigate
        
        ctk.CTkLabel(
            self, text="◈", font=("Courier New", 24, "bold"),
            text_color=COLORS["accent_purple"]
        ).pack(pady=(15, 5))
        
        ctk.CTkFrame(self, height=1, fg_color=COLORS["border"]).pack(fill="x", padx=10, pady=5)
        
        self.nav_buttons = {}
        nav_items = [
            ("chat", "💬"), ("system", "🖥️"), ("security", "🔒"),
            ("brain", "🧠"), ("status", "📊"), ("logs", "📝"),
        ]
        
        for key, icon in nav_items:
            btn = ctk.CTkButton(
                self, text=icon, font=("Segoe UI Emoji", 16),
                width=50, height=44, fg_color="transparent",
                hover_color=COLORS["bg_tertiary"], corner_radius=8,
                command=lambda k=key: self.on_navigate(k)
            )
            btn.pack(pady=2)
            self.nav_buttons[key] = btn
        
        self.status_indicator = ctk.CTkLabel(
            self, text="●", font=("Courier New", 14),
            text_color=COLORS["accent_red"]
        )
        self.status_indicator.pack(side="bottom", pady=15)
    
    def set_connected(self, connected: bool):
        color = COLORS["accent_teal"] if connected else COLORS["accent_red"]
        self.status_indicator.configure(text_color=color)


class ChatPanel(ctk.CTkFrame):
    """Enhanced chat interface with integrated stats"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], **kwargs)
        
        self.live_stats = LiveStatsPanel(self, height=120)
        self.live_stats.pack(fill="x", side="top", padx=2, pady=2)
        
        self._build_chat_interface()
    
    def _build_chat_interface(self):
        main_container = ctk.CTkFrame(self, fg_color="transparent")
        main_container.pack(fill="both", expand=True)
        
        self.header = ctk.CTkFrame(main_container, fg_color=COLORS["bg_secondary"], height=50)
        self.header.pack(fill="x")
        self.header.pack_propagate(False)
        
        ctk.CTkLabel(
            self.header, text="💬 ITHERIS COMMAND CENTER v4.0",
            font=("Inter", 14, "bold"), text_color=COLORS["text_primary"]
        ).pack(side="left", padx=15, pady=10)
        
        self.history_frame = ctk.CTkScrollableFrame(
            main_container, fg_color=COLORS["bg_primary"],
            scrollbar_button_color=COLORS["bg_tertiary"]
        )
        self.history_frame.pack(fill="both", expand=True, padx=10, pady=5)
        
        self.input_frame = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=70)
        self.input_frame.pack(fill="x", side="bottom")
        self.input_frame.pack_propagate(False)
        
        self.input = ctk.CTkEntry(
            self.input_frame, placeholder_text="Type message... (use / for commands)",
            font=("Inter", 12), fg_color=COLORS["bg_tertiary"],
            border_color=COLORS["border"], text_color=COLORS["text_primary"], height=44
        )
        self.input.pack(side="left", fill="x", expand=True, padx=(15, 10), pady=13)
        self.input.bind("<Return>", self._on_enter)
        
        self.send_btn = ctk.CTkButton(
            self.input_frame, text="Send", width=80, font=("Inter", 12, "bold"),
            fg_color=COLORS["accent_purple"], hover_color="#8b5cf6", command=self._on_send
        )
        self.send_btn.pack(side="right", padx=(0, 15), pady=13)
        
        self.on_send: Optional[Callable[[str], None]] = None
        self.on_command: Optional[Callable[[str], None]] = None
    
    def _on_enter(self, event):
        self._on_send()
    
    def _on_send(self):
        text = self.input.get().strip()
        if not text:
            return
        self.input.delete(0, "end")
        
        if text.startswith("/"):
            if self.on_command:
                self.on_command(text)
        else:
            if self.on_send:
                self.on_send(text)
    
    def add_message(self, entry: ChatEntry):
        bubble = self._make_bubble(entry)
        bubble.pack(fill="x", padx=5, pady=5, anchor="w")
        self.history_frame.after(50, lambda: self._scroll_to_bottom())
    
    def _make_bubble(self, entry: ChatEntry) -> ctk.CTkFrame:
        is_user = entry.role == "user"
        
        outer = ctk.CTkFrame(self.history_frame, fg_color="transparent")
        
        fg = COLORS["accent_purple"] if is_user else COLORS["bg_tertiary"]
        pad = (100, 0) if is_user else (0, 60)
        label_text = "You" if is_user else "ITHERIS"
        label_color = COLORS["accent_purple"] if is_user else COLORS["accent_teal"]
        
        meta = ctk.CTkFrame(outer, fg_color="transparent")
        meta.pack(fill="x", padx=pad)
        
        ctk.CTkLabel(
            meta, text=label_text, font=("Inter", 10, "bold"), text_color=label_color
        ).pack(side="left")
        
        ctk.CTkLabel(
            meta, text=entry.timestamp, font=("Inter", 9), text_color=COLORS["text_muted"]
        ).pack(side="right")
        
        bubble = ctk.CTkFrame(outer, fg_color=fg, corner_radius=12)
        bubble.pack(fill="x", padx=pad, pady=(2, 0))
        
        content_label = ctk.CTkLabel(
            bubble, text=entry.content, wraplength=600, justify="left",
            font=("Inter", 11), text_color=COLORS["text_primary"]
        )
        content_label.pack(padx=12, pady=10, anchor="w")
        
        if entry.metadata.get("kernel_decision"):
            kd = entry.metadata["kernel_decision"]
            risk = entry.metadata.get("risk_score", 0.0)
            kd_color = COLORS["accent_teal"] if kd == "APPROVED" else COLORS["accent_red"]
            
            footer = ctk.CTkFrame(outer, fg_color="transparent")
            footer.pack(fill="x", padx=pad)
            
            ctk.CTkLabel(
                footer, text=f"Kernel: {kd} · risk {risk:.4f}",
                font=("Inter", 9), text_color=kd_color
).pack(side="left", pady=2)
        
        return outer
    
    def _scroll_to_bottom(self):
        try:
            self.history_frame._parent_canvas.yview_moveto(1)
        except AttributeError:
            self.history_frame.canvas.yview_moveto(1)
    
    def set_thinking(self, thinking: bool):
        if thinking:
            self.send_btn.configure(text="...", state="disabled", fg_color=COLORS["bg_tertiary"])
        else:
            self.send_btn.configure(text="Send", state="normal", fg_color=COLORS["accent_purple"])


# ============================================================================
# SYSTEM PANEL
# ============================================================================

class SystemPanel(ctk.CTkFrame):
    """System control panel"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], **kwargs)
        self._build_ui()
    
    def _build_ui(self):
        header = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=50)
        header.pack(fill="x")
        header.pack_propagate(False)
        
        ctk.CTkLabel(header, text="🖥️ System Control", font=("Inter", 14, "bold"),
                     text_color=COLORS["text_primary"]).pack(side="left", padx=15, pady=10)
        
        refresh_btn = ctk.CTkButton(header, text="↻ Refresh", width=90, font=("Inter", 11),
                                    fg_color=COLORS["bg_tertiary"], command=self._refresh)
        refresh_btn.pack(side="right", padx=15)
        
        self.process_frame = ctk.CTkScrollableFrame(self, fg_color=COLORS["bg_secondary"])
        self.process_frame.pack(fill="both", expand=True, padx=10, pady=10)
        
        self._local_processes = []
        if PSUTIL_AVAILABLE:
            self._refresh()
    
    def _refresh(self):
        for widget in self.process_frame.winfo_children():
            widget.destroy()
        
        if not PSUTIL_AVAILABLE:
            ctk.CTkLabel(self.process_frame, text="psutil not available",
                         text_color=COLORS["text_muted"]).pack(pady=20)
            return
        
        processes = []
        for proc in psutil.process_iter(['pid', 'name', 'cpu_percent', 'memory_info', 'status']):
            try:
                info = proc.info
                processes.append({
                    "pid": info["pid"], "name": info["name"],
                    "cpu": info["cpu_percent"] or 0.0,
                    "mem": info["memory_info"].rss if info["memory_info"] else 0,
                    "status": info["status"]
                })
            except (psutil.NoSuchProcess, psutil.AccessDenied):
                pass
        
        processes.sort(key=lambda x: x["cpu"], reverse=True)
        
        header = ctk.CTkFrame(self.process_frame, fg_color=COLORS["bg_card"], height=30)
        header.pack(fill="x")
        for txt, w in [("PID", 70), ("Name", 150), ("CPU%", 60), ("Memory", 80), ("Status", 80)]:
            ctk.CTkLabel(header, text=txt, width=w, font=("Inter", 10, "bold")).pack(side="left", padx=2)
        
        for proc in processes[:50]:
            row = ctk.CTkFrame(self.process_frame, fg_color="transparent", height=25)
            row.pack(fill="x", pady=1)
            ctk.CTkLabel(row, text=str(proc["pid"]), width=70, font=("Inter", 9)).pack(side="left")
            ctk.CTkLabel(row, text=proc["name"][:20], width=150, font=("Inter", 9)).pack(side="left")
            ctk.CTkLabel(row, text=f"{proc['cpu']:.1f}", width=60, font=("Inter", 9)).pack(side="left")
            ctk.CTkLabel(row, text=self._fmt_bytes(proc["mem"]), width=80, font=("Inter", 9)).pack(side="left")
            ctk.CTkLabel(row, text=proc["status"], width=80, font=("Inter", 9)).pack(side="left")
    
    def _fmt_bytes(self, b):
        for u in ['B', 'KB', 'MB', 'GB']:
            if b < 1024: return f"{b:.1f}{u}"
            b /= 1024
        return f"{b:.1f}TB"


# ============================================================================
# SECURITY PANEL
# ============================================================================

class SecurityPanel(ctk.CTkFrame):
    """Security control panel"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], **kwargs)
        self._build_ui()
    
    def _build_ui(self):
        header = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=50)
        header.pack(fill="x")
        header.pack_propagate(False)
        
        ctk.CTkLabel(header, text="🔒 Security Control", font=("Inter", 14, "bold"),
                     text_color=COLORS["text_primary"]).pack(side="left", padx=15, pady=10)
        
        actions = ctk.CTkFrame(self, fg_color="transparent")
        actions.pack(fill="x", padx=15, pady=10)
        
        for txt, cmd in [("🚫 Ban IP", self._ban_ip), ("⚡ Lockdown", self._lockdown)]:
            ctk.CTkButton(actions, text=txt, width=120, font=("Inter", 11),
                          fg_color=COLORS["danger"] if "Ban" in txt else COLORS["accent_red"],
                          command=cmd).pack(side="left", padx=5)
        
        self.log_frame = ctk.CTkScrollableFrame(self, fg_color=COLORS["bg_secondary"])
        self.log_frame.pack(fill="both", expand=True, padx=10, pady=5)
        
        for txt in ["Security events will appear here...", "Firewall active", "Containment: INACTIVE"]:
            ctk.CTkLabel(self.log_frame, text=txt, font=("Inter", 10),
                         text_color=COLORS["text_muted"]).pack(anchor="w", padx=10, pady=2)
    
    def _ban_ip(self):
        dialog = ctk.CTkToplevel(self)
        dialog.title("Ban IP")
        dialog.geometry("400x150")
        dialog.configure(fg_color=COLORS["bg_primary"])
        dialog.grab_set()
        
        entry = ctk.CTkEntry(dialog, placeholder_text="IP Address", width=200)
        entry.pack(pady=20)
        
        ctk.CTkButton(dialog, text="Ban", command=lambda: (self._do_ban(entry.get()), dialog.destroy()),
                      fg_color=COLORS["danger"]).pack()
    
    def _do_ban(self, ip):
        self._add_log(f"Banned IP: {ip}", "WARN")
    
    def _lockdown(self):
        self._add_log("LOCKDOWN ACTIVATED", "CRITICAL")
    
    def _add_log(self, msg, level="INFO"):
        ctk.CTkLabel(self.log_frame, text=f"[{level}] {msg}", font=("Inter", 10),
                     text_color=COLORS.get(level.lower(), COLORS["text_primary"])).pack(anchor="w", padx=10)


# ============================================================================
# BRAIN PANEL
# ============================================================================

class BrainPanel(ctk.CTkFrame):
    """Brain and kernel control panel"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], **kwargs)
        self._build_ui()
    
    def _build_ui(self):
        content = ctk.CTkScrollableFrame(self, fg_color=COLORS["bg_primary"])
        content.pack(fill="both", expand=True, padx=10, pady=10)
        
        frame = ctk.CTkFrame(content, fg_color=COLORS["bg_secondary"], corner_radius=8)
        frame.pack(fill="x", pady=10)
        
        ctk.CTkLabel(frame, text="Trust Level Override", font=("Inter", 12, "bold"),
                     text_color=COLORS["text_primary"]).pack(anchor="w", padx=15, pady=(15, 10))
        
        trust_frame = ctk.CTkFrame(frame, fg_color="transparent")
        trust_frame.pack(padx=15)
        
        for i in range(5):
            ctk.CTkButton(trust_frame, text=f"T:{i}", width=60, font=("Inter", 11, "bold"),
                          fg_color=COLORS["bg_tertiary"]).pack(side="left", padx=3)
        
        ctk.CTkLabel(frame, text="Current: TRUST_MODERATE (T:2)", font=("Inter", 10),
                     text_color=COLORS["accent_teal"]).pack(anchor="w", padx=15, pady=(5, 15))
        
        cap_frame = ctk.CTkFrame(content, fg_color=COLORS["bg_secondary"], corner_radius=8)
        cap_frame.pack(fill="x", pady=10)
        
        ctk.CTkLabel(cap_frame, text="Capability Controls", font=("Inter", 12, "bold"),
                     text_color=COLORS["text_primary"]).pack(anchor="w", padx=15, pady=(15, 10))
        
        for cap in ["shell_exec", "http_request", "file_write", "network_scan"]:
            row = ctk.CTkFrame(cap_frame, fg_color="transparent")
            row.pack(fill="x", padx=15, pady=2)
            ctk.CTkSwitch(row, text=cap, font=("Inter", 10)).pack(side="left")
        
        ctk.CTkButton(cap_frame, text="Save Configuration", width=150,
                      font=("Inter", 11), fg_color=COLORS["accent_teal"]).pack(pady=(10, 15))


# ============================================================================
# STATUS PANEL
# ============================================================================

class StatusPanel(ctk.CTkFrame):
    """System status dashboard"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], **kwargs)
        self._build_ui()
    
    def _build_ui(self):
        content = ctk.CTkFrame(self, fg_color="transparent")
        content.pack(fill="both", expand=True, padx=10, pady=10)
        content.grid_columnconfigure(0, weight=1)
        content.grid_columnconfigure(1, weight=1)
        
        card1 = self._card(content, 0, 0, "Health Status", "● HEALTHY")
        card2 = self._card(content, 0, 1, "Consciousness Metrics", "Φ: 0.85")
        card3 = self._card(content, 1, 0, "Kernel Statistics", "Actions: 0")
        card4 = self._card(content, 1, 1, "Hardware Status", "Guard: Active")
    
    def _card(self, parent, row, col, title, value):
        card = ctk.CTkFrame(parent, fg_color=COLORS["bg_secondary"], corner_radius=8)
        card.grid(row=row, column=col, padx=5, pady=5, sticky="nsew")
        
        ctk.CTkLabel(card, text=title, font=("Inter", 12, "bold"),
                     text_color=COLORS["text_primary"]).pack(anchor="w", padx=15, pady=(15, 5))
        ctk.CTkLabel(card, text=value, font=("Inter", 14),
                     text_color=COLORS["accent_teal"]).pack(anchor="w", padx=15, pady=10)
        return card


# ============================================================================
# LOGS PANEL
# ============================================================================

class LogsPanel(ctk.CTkFrame):
    """System logs viewer"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], **kwargs)
        self._build_ui()
    
    def _build_ui(self):
        header = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=50)
        header.pack(fill="x")
        header.pack_propagate(False)
        
        ctk.CTkLabel(header, text="📝 System Logs", font=("Inter", 14, "bold"),
                     text_color=COLORS["text_primary"]).pack(side="left", padx=15, pady=10)
        
        self.log_text = ctk.CTkTextbox(self, fg_color=COLORS["bg_secondary"],
                                       text_color=COLORS["text_primary"], font=("Courier New", 10))
        self.log_text.pack(fill="both", expand=True, padx=10, pady=10)
        
        for entry in ["[00:00:00] [INFO] System initialized", "[00:00:01] [INFO] Daemon connected"]:
            self.log_text.insert("end", entry + "\n")
    
    def add_log_entry(self, entry: str, level: str = "INFO"):
        self.log_text.insert("end", f"[{datetime.now().strftime('%H:%M:%S')}] [{level}] {entry}\n")
        self.log_text.see("end")


class ITHERISControlCenter(ctk.CTk):
    def __init__(self):
        super().__init__()
        
        self.title("ITHERIS Command Center v4.0")
        self.geometry("1200x800")
        self.configure(fg_color=COLORS["bg_primary"])
        
        self.zmq_client: Optional[ITHERISZMQClient] = None
        self.is_connected = False
        self._stop_polling = threading.Event()
        
        self._build_ui()
        self._connect()
    
    def _build_ui(self):
        self.main_frame = ctk.CTkFrame(self, fg_color=COLORS["bg_primary"])
        self.main_frame.pack(fill="both", expand=True)
        
        self.sidebar = NavSidebar(self.main_frame, on_navigate=self._on_navigate)
        self.sidebar.pack(side="left", fill="y")
        
        divider = ctk.CTkFrame(self.main_frame, fg_color=COLORS["border"], width=1)
        divider.pack(side="left", fill="y")
        
        self.content_frame = ctk.CTkFrame(self.main_frame, fg_color=COLORS["bg_primary"])
        self.content_frame.pack(side="left", fill="both", expand=True)
        
        self.panels: Dict[str, ctk.CTkFrame] = {}
        self.panels["chat"] = ChatPanel(self.content_frame)
        self.panels["chat"].on_send = self._on_user_send
        self.panels["chat"].on_command = self._on_chat_command
        
        self.panels["system"] = SystemPanel(self.content_frame)
        self.panels["security"] = SecurityPanel(self.content_frame)
        self.panels["brain"] = BrainPanel(self.content_frame)
        self.panels["status"] = StatusPanel(self.content_frame)
        self.panels["logs"] = LogsPanel(self.content_frame)
        
        self._show_panel("chat")
        
        self.status_bar = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=30)
        self.status_bar.pack(fill="x", side="bottom")
        self.status_bar.pack_propagate(False)
        
        self.status_label = ctk.CTkLabel(
            self.status_bar, text="Initializing...", font=("Inter", 10),
            text_color=COLORS["text_muted"]
        )
        self.status_label.pack(side="left", padx=15)
    
    def _show_panel(self, panel_name: str):
        for name, panel in self.panels.items():
            if name == panel_name:
                panel.pack(fill="both", expand=True)
            else:
                panel.pack_forget()
    
    def _on_navigate(self, view: str):
        self._show_panel(view)
    
    def _connect(self):
        try:
            self.zmq_client = ITHERISZMQClient()
            self.zmq_client.on_response = self._on_response
            self.zmq_client.on_approval = self._on_approval
            self.zmq_client.on_metrics = self._on_metrics
            self.zmq_client.on_error = self._on_error
            
            self.is_connected = True
            self.sidebar.set_connected(True)
            self.status_label.configure(text="Connected to ITHERIS daemon", text_color=COLORS["accent_teal"])
        except Exception as e:
            self.is_connected = False
            self.sidebar.set_connected(False)
            self.status_label.configure(text=f"Offline: {e}", text_color=COLORS["accent_red"])
    
    def _on_user_send(self, text: str):
        ts = datetime.now().strftime("%H:%M:%S")
        self.panels["chat"].add_message(ChatEntry("user", text, ts))
        self.panels["chat"].set_thinking(True)
        self.status_label.configure(text="Processing...")
        
        if self.zmq_client:
            self.zmq_client.send(text)
    
    def _on_chat_command(self, command: str):
        if command == "/help":
            self.panels["chat"].add_message(ChatEntry(
                "system", "/help /status /logs /capability", datetime.now().strftime("%H:%M:%S")
            ))
    
    def _on_response(self, data: dict):
        self.after(0, lambda: self._handle_response(data))
    
    def _handle_response(self, data: dict):
        ts = datetime.now().strftime("%H:%M:%S")
        self.panels["chat"].add_message(ChatEntry(
            role="itheris", content=data.get("content", ""), timestamp=ts,
            metadata={"kernel_decision": data.get("kernel_decision", ""), "risk_score": data.get("risk_score", 0.0)}
        ))
        self.panels["chat"].set_thinking(False)
        self.status_label.configure(text="Ready", text_color=COLORS["accent_teal"])
    
    def _on_approval(self, data: dict):
        self.after(0, lambda: self._show_approval(data))
    
    def _show_approval(self, data: dict):
        pid = data.get("proposal_id", "")
        risk = data.get("risk_score", 0.0)
        action = data.get("action", "unknown")
        
        dialog = ctk.CTkToplevel(self)
        dialog.title("Kernel Approval Required")
        dialog.geometry("500x300")
        dialog.configure(fg_color=COLORS["bg_primary"])
        dialog.grab_set()
        
        risk_color = COLORS["accent_red"] if risk > 0.05 else COLORS["accent_amber"] if risk > 0.02 else COLORS["accent_teal"]
        
        ctk.CTkLabel(dialog, text="Action Requires Approval", font=("Inter", 14, "bold"), text_color=COLORS["text_primary"]).pack(pady=20)
        ctk.CTkLabel(dialog, text=f"Risk Score: {risk:.4f}", font=("Inter", 12, "bold"), text_color=risk_color).pack()
        ctk.CTkLabel(dialog, text=f"Action: {action}", font=("Inter", 11), text_color=COLORS["text_primary"]).pack(pady=10)
        
        btn_frame = ctk.CTkFrame(dialog, fg_color="transparent")
        btn_frame.pack(pady=20)
        
        def approve():
            self.zmq_client.approve(pid, True)
            dialog.destroy()
        
        def deny():
            self.zmq_client.approve(pid, False)
            dialog.destroy()
        
        ctk.CTkButton(btn_frame, text="Deny", width=100, fg_color=COLORS["danger"], command=deny).pack(side="left", padx=5)
        ctk.CTkButton(btn_frame, text="Approve", width=100, fg_color=COLORS["accent_teal"], command=approve).pack(side="left", padx=5)
    
    def _on_metrics(self, data: dict):
        self.after(0, lambda: self._update_metrics(data))
    
    def _update_metrics(self, data: dict):
        self.panels["chat"].live_stats.update_metrics(data)
    
    def _on_error(self, data: dict):
        self.after(0, lambda: self.panels["chat"].add_message(ChatEntry(
            "system", f"Error: {data.get('error', 'unknown')}", datetime.now().strftime("%H:%M:%S")
        )))
    
    def _on_close(self):
        self._stop_polling.set()
        if self.zmq_client:
            self.zmq_client.stop()
        self.destroy()


if __name__ == "__main__":
    app = ITHERISControlCenter()
    app.protocol("WM_DELETE_WINDOW", app._on_close)
    app.mainloop()