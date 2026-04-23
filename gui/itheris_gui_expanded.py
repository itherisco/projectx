#!/usr/bin/env python3
"""
ITHERIS SOVEREIGN - Control Center v3.0

A comprehensive control center for the ITHERIS sovereign AI system.
Features: Chat, System Control, Security Management, IoT/Automation, 
Brain/Kernel Control, Status Dashboard, Logs, Settings

Requirements:
    pip install customtkinter pyzmq requests psutil send2trash watchdog

Author: ITHERIS Architecture Team
Version: 3.0.0
"""

import customtkinter as ctk
import zmq
import json
import threading
import uuid
import queue
import numpy as np
import os
import sys
import time
from datetime import datetime
from dataclasses import dataclass, field
from typing import Optional, Dict, List, Any, Callable

# Add parent directory for imports
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

try:
    import sounddevice as sd
    SOUNDDEVICE_AVAILABLE = True
except ImportError:
    SOUNDDEVICE_AVAILABLE = False
    print("[GUI] sounddevice not available - voice wake word disabled")

# Import API client
try:
    from api_client import ItherisAPIClient, APIResponse, get_api_client
    API_CLIENT_AVAILABLE = True
except ImportError as e:
    print(f"[GUI] API client not available: {e}")
    API_CLIENT_AVAILABLE = False

try:
    import psutil
    PSUTIL_AVAILABLE = True
except ImportError:
    PSUTIL_AVAILABLE = False
    print("[GUI] psutil not available - local process monitoring disabled")

ctk.set_appearance_mode("dark")
ctk.set_default_color_theme("blue")

CHAT_PORT = int(os.environ.get("ITHERIS_CHAT_PORT", "5555"))
METRICS_PORT = int(os.environ.get("ITHERIS_METRICS_PORT", "5556"))
DAEMON_HTTP_PORT = int(os.environ.get("ITHERIS_HTTP_PORT", "8080"))

COLORS = {
    "bg_primary": "#0d1117",
    "bg_secondary": "#161b22",
    "bg_tertiary": "#21262d",
    "bg_card": "#30363d",
    "border": "#484f58",
    "text_primary": "#e6edf3",
    "text_muted": "#8b949e",
    "text_secondary": "#6e7681",
    "accent_purple": "#a371f7",
    "accent_teal": "#3fb950",
    "accent_amber": "#d29922",
    "accent_coral": "#f0883e",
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
    metadata: dict = field(default_factory=dict)


@dataclass
class Metrics:
    phi: float = 0.0
    mcai: float = 0.0
    gws: float = 0.0
    wmc: float = 0.0
    bci: float = 0.0
    tcs: float = 0.0
    trust_level: str = "TRUST_LIMITED"
    cycle_count: int = 0
    alert_level: str = "normal"


# =============================================================================
# ZMQ CLIENT (Enhanced from original)
# =============================================================================

class ITHERISZMQClient:
    """Enhanced ZMQ client for daemon communication"""
    
    def __init__(self, host="localhost"):
        self.ctx = zmq.Context()
        self.dealer = self.ctx.socket(zmq.REQ)
        self.sub = self.ctx.socket(zmq.SUB)
        self.session = str(uuid.uuid4())[:8]
        
        self.dealer.connect(f"tcp://{host}:{CHAT_PORT}")
        self.sub.connect(f"tcp://{host}:{METRICS_PORT}")
        self.sub.setsockopt_string(zmq.SUBSCRIBE, "")
        
        self.on_response: Optional[Callable] = None
        self.on_approval: Optional[Callable] = None
        self.on_metrics: Optional[Callable] = None
        self.on_error: Optional[Callable] = None
        self.on_capability_result: Optional[Callable] = None
        self._running = True
        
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
        self.dealer.send_string(payload)
        return msg_id
    
    def send_capability_request(self, capability: str, params: Dict[str, Any]) -> str:
        """Send capability execution request"""
        msg_id = str(uuid.uuid4())[:12]
        payload = json.dumps({
            "type": "execute_capability",
            "session_id": self.session,
            "message_id": msg_id,
            "capability": capability,
            "params": params,
        })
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
        self.dealer.send_string(payload)
    
    def ping(self):
        payload = json.dumps({
            "type": "attention_ping",
            "session_id": self.session,
        })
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
                elif t == "capability_result" and self.on_capability_result:
                    self.on_capability_result(data)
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


# =============================================================================
# WAKE WORD ENGINE (from original)
# =============================================================================

class WakeWordEngine:
    SAMPLE_RATE = 16000
    CHUNK_SAMPLES = 1600
    VAD_THRESHOLD = 0.02
    WAKE_THRESHOLD = 0.5
    POST_WAKE_SECS = 3.0
    WAKE_WORD = "itheris"

    def __init__(self, on_command_callback):
        self.on_command = on_command_callback
        self.audio_queue = queue.Queue(maxsize=50)
        self.command_queue = queue.Queue(maxsize=10)
        self._running = False
        self._oww = None
        self._moonshine = None
        self._models_loaded = False

    def _load_models(self):
        if not SOUNDDEVICE_AVAILABLE:
            return
        try:
            import openwakeword
            from openwakeword.model import Model as OWWModel
            self._oww = OWWModel(
                wakeword_models=["hey_jarvis"],
                inference_framework="onnx",
                enable_speex_noise_suppression=False
            )
            print("[WakeWord] openWakeWord model loaded")
        except ImportError:
            self._oww = None
        try:
            from moonshine_onnx import MoonshineOnnxModel
            self._moonshine = MoonshineOnnxModel(model_name="moonshine/tiny")
            print("[WakeWord] Moonshine tiny loaded")
        except ImportError:
            self._moonshine = None
        self._models_loaded = True

    def start(self):
        if not self._models_loaded:
            self._load_models()
        if self._oww is None or self._moonshine is None:
            print("[WakeWord] Models not loaded - wake word disabled")
            return
        self._running = True
        threading.Thread(target=self._audio_capture_thread, daemon=True).start()
        threading.Thread(target=self._wake_word_thread, daemon=True).start()
        threading.Thread(target=self._command_sender_thread, daemon=True).start()
        print(f"[WakeWord] Listening for '{self.WAKE_WORD}'...")

    def stop(self):
        self._running = False
        self._oww = None
        self._moonshine = None
        self._models_loaded = False

    def _audio_capture_thread(self):
        if not SOUNDDEVICE_AVAILABLE:
            return
        def _callback(indata, frames, time_info, status):
            if self._running:
                try:
                    self.audio_queue.put_nowait(indata[:, 0].copy())
                except queue.Full:
                    pass
        with sd.InputStream(
            samplerate=self.SAMPLE_RATE,
            channels=1,
            dtype='float32',
            blocksize=self.CHUNK_SAMPLES,
            callback=_callback
        ):
            while self._running:
                sd.sleep(100)

    def _wake_word_thread(self):
        recording = False
        record_buffer = []
        record_chunks = 0
        target_chunks = int(self.POST_WAKE_SECS * self.SAMPLE_RATE / self.CHUNK_SAMPLES)
        while self._running:
            try:
                chunk = self.audio_queue.get(timeout=0.5)
            except queue.Empty:
                continue
            if recording:
                record_buffer.append(chunk)
                record_chunks += 1
                if record_chunks >= target_chunks:
                    audio_data = np.concatenate(record_buffer)
                    self.command_queue.put(audio_data)
                    recording = False
                    record_buffer = []
                    record_chunks = 0
            else:
                rms = np.sqrt(np.mean(chunk ** 2))
                if rms < self.VAD_THRESHOLD:
                    continue
                prediction = self._oww.predict(chunk)
                score = max(prediction.values()) if prediction else 0.0
                if score >= self.WAKE_THRESHOLD:
                    print(f"[WakeWord] Wake word detected!")
                    recording = True
                    record_buffer = [chunk]
                    record_chunks = 1
                    self._oww.reset()

    def _command_sender_thread(self):
        while self._running:
            try:
                audio_data = self.command_queue.get(timeout=0.5)
            except queue.Empty:
                continue
            try:
                tokens = self._moonshine.generate(audio_data[np.newaxis])
                transcript = self._moonshine.tokenizer.decode_batch(tokens)[0].strip()
                lower = transcript.lower()
                for variation in [self.WAKE_WORD, "itheris", "ethereal", "etheris"]:
                    if lower.startswith(variation):
                        transcript = transcript[len(variation):].strip()
                        break
                if transcript:
                    print(f"[WakeWord] Transcribed: '{transcript}'")
                    self.on_command(transcript)
            except Exception as e:
                print(f"[WakeWord] Transcription error: {e}")


# =============================================================================
# NAVIGATION SIDEBAR
# =============================================================================

class NavSidebar(ctk.CTkFrame):
    """Collapsible navigation sidebar"""
    
    def __init__(self, parent, on_navigate: Callable[[str], None], **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_secondary"], width=60, **kwargs)
        self.pack_propagate(False)
        self.on_navigate = on_navigate
        self._expanded = False
        
        # Logo/Header
        self.logo_frame = ctk.CTkFrame(self, fg_color="transparent", height=60)
        self.logo_frame.pack(fill="x", pady=(10, 5))
        self.logo_frame.pack_propagate(False)
        
        ctk.CTkLabel(
            self.logo_frame,
            text="◈",
            font=("Courier New", 24, "bold"),
            text_color=COLORS["accent_purple"]
        ).pack(expand=True)
        
        # Navigation buttons
        self.nav_buttons = {}
        nav_items = [
            ("chat", "💬", "Chat"),
            ("system", "🖥️", "System"),
            ("security", "🔒", "Security"),
            ("iot", "📡", "IoT"),
            ("brain", "🧠", "Brain"),
            ("status", "📊", "Status"),
            ("logs", "📝", "Logs"),
            ("settings", "⚙️", "Settings"),
        ]
        
        for key, icon, label in nav_items:
            btn = self._create_nav_button(key, icon, label)
            self.nav_buttons[key] = btn
            btn.pack(fill="x", padx=5, pady=2)
        
        # Connection status at bottom
        self.conn_frame = ctk.CTkFrame(self, fg_color=COLORS["bg_tertiary"], height=40)
        self.conn_frame.pack(fill="x", side="bottom", padx=5, pady=5)
        self.conn_frame.pack_propagate(False)
        
        self.conn_indicator = ctk.CTkLabel(
            self.conn_frame,
            text="●",
            font=("Courier New", 14),
            text_color=COLORS["accent_red"]
        )
        self.conn_indicator.pack(expand=True)
        
        self.current_view = "chat"
        self._update_active_button()
    
    def _create_nav_button(self, key: str, icon: str, label: str) -> ctk.CTkButton:
        """Create navigation button"""
        btn = ctk.CTkButton(
            self,
            text=f"{icon}",
            font=("Segoe UI Emoji", 16),
            width=50,
            height=44,
            fg_color="transparent",
            hover_color=COLORS["bg_tertiary"],
            corner_radius=8,
            command=lambda k=key: self._on_navigate(k)
        )
        btn._nav_key = key
        btn._nav_label = label
        return btn
    
    def _on_navigate(self, key: str):
        """Handle navigation"""
        self.current_view = key
        self._update_active_button()
        self.on_navigate(key)
    
    def _update_active_button(self):
        """Update button styling to show active view"""
        for key, btn in self.nav_buttons.items():
            if key == self.current_view:
                btn.configure(fg_color=COLORS["accent_purple"])
            else:
                btn.configure(fg_color="transparent")
    
    def set_connected(self, connected: bool):
        """Update connection indicator"""
        color = COLORS["accent_teal"] if connected else COLORS["accent_red"]
        self.conn_indicator.configure(text_color=color)


# =============================================================================
# CHAT PANEL
# =============================================================================

class ChatPanel(ctk.CTkFrame):
    """Enhanced chat interface"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], **kwargs)
        
        # Header
        self.header = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=50)
        self.header.pack(fill="x")
        self.header.pack_propagate(False)
        
        ctk.CTkLabel(
            self.header,
            text="💬 Chat Interface",
            font=("Inter", 14, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(side="left", padx=15, pady=10)
        
        # Command hints
        ctk.CTkLabel(
            self.header,
            text="Try: /capability, /status, /logs, /help",
            font=("Inter", 10),
            text_color=COLORS["text_muted"]
        ).pack(side="right", padx=15)
        
        # Chat history
        self.history_frame = ctk.CTkScrollableFrame(
            self,
            fg_color=COLORS["bg_primary"],
            scrollbar_button_color=COLORS["bg_tertiary"]
        )
        self.history_frame.pack(fill="both", expand=True, padx=10, pady=10)
        
        # Input area
        self.input_frame = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=70)
        self.input_frame.pack(fill="x", side="bottom")
        self.input_frame.pack_propagate(False)
        
        self.input = ctk.CTkEntry(
            self.input_frame,
            placeholder_text="Talk to ITHERIS... (use / for commands)",
            font=("Inter", 12),
            fg_color=COLORS["bg_tertiary"],
            border_color=COLORS["border"],
            text_color=COLORS["text_primary"],
            height=44
        )
        self.input.pack(side="left", fill="x", expand=True, padx=(15, 10), pady=13)
        self.input.bind("<Return>", self._on_enter)
        
        self.send_btn = ctk.CTkButton(
            self.input_frame,
            text="Send",
            width=80,
            font=("Inter", 12, "bold"),
            fg_color=COLORS["accent_purple"],
            hover_color="#8b5cf6",
            command=self._on_send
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
        
        # Handle commands
        if text.startswith("/"):
            if self.on_command:
                self.on_command(text)
        else:
            if self.on_send:
                self.on_send(text)
    
    def add_message(self, entry: ChatEntry):
        """Add message to chat"""
        bubble = self._make_bubble(entry)
        bubble.pack(fill="x", padx=5, pady=5, anchor="w")
        self.history_frame.after(50, lambda: self.history_frame._parent_canvas.yview_moveto(1))
    
    def _make_bubble(self, entry: ChatEntry) -> ctk.CTkFrame:
        """Create message bubble"""
        is_user = entry.role == "user"
        is_kernel = entry.role == "kernel"
        is_system = entry.role == "system"
        
        outer = ctk.CTkFrame(self.history_frame, fg_color="transparent")
        
        if is_user:
            fg = COLORS["accent_purple"]
            pad = (100, 0)
            label_text = "You"
            label_color = COLORS["accent_purple"]
        elif is_kernel:
            fg = COLORS["bg_card"]
            pad = (0, 100)
            label_text = "Kernel"
            label_color = COLORS["accent_amber"]
        elif is_system:
            fg = COLORS["bg_tertiary"]
            pad = (0, 0)
            label_text = "System"
            label_color = COLORS["text_muted"]
        else:
            fg = COLORS["bg_tertiary"]
            pad = (0, 60)
            label_text = "ITHERIS"
            label_color = COLORS["accent_teal"]
        
        # Meta row
        meta = ctk.CTkFrame(outer, fg_color="transparent")
        meta.pack(fill="x", padx=(pad[0], pad[1]))
        
        ctk.CTkLabel(
            meta,
            text=label_text,
            font=("Inter", 10, "bold"),
            text_color=label_color
        ).pack(side="left")
        
        ctk.CTkLabel(
            meta,
            text=entry.timestamp,
            font=("Inter", 9),
            text_color=COLORS["text_muted"]
        ).pack(side="right")
        
        # Bubble
        bubble = ctk.CTkFrame(outer, fg_color=fg, corner_radius=12)
        bubble.pack(fill="x", padx=(pad[0], pad[1]), pady=(2, 0))
        
        content_label = ctk.CTkLabel(
            bubble,
            text=entry.content,
            wraplength=600,
            justify="left",
            font=("Inter", 11),
            text_color=COLORS["text_primary"]
        )
        content_label.pack(padx=12, pady=10, anchor="w")
        
        # Metadata footer
        if entry.metadata.get("kernel_decision"):
            kd = entry.metadata["kernel_decision"]
            risk = entry.metadata.get("risk_score", 0.0)
            kd_color = COLORS["accent_teal"] if kd == "APPROVED" else COLORS["accent_red"]
            
            footer = ctk.CTkFrame(outer, fg_color="transparent")
            footer.pack(fill="x", padx=(pad[0], pad[1]))
            
            ctk.CTkLabel(
                footer,
                text=f"Kernel: {kd} · risk {risk:.4f} · {entry.metadata.get('trust_level', '')}",
                font=("Inter", 9),
                text_color=kd_color
            ).pack(side="left", pady=2)
        
        return outer
    
    def set_thinking(self, thinking: bool):
        """Show/hide thinking indicator"""
        if thinking:
            self.send_btn.configure(text="...", state="disabled", fg_color=COLORS["bg_tertiary"])
        else:
            self.send_btn.configure(text="Send", state="normal", fg_color=COLORS["accent_purple"])


# =============================================================================
# SYSTEM CONTROL PANEL
# =============================================================================

class SystemControlPanel(ctk.CTkFrame):
    """System and process control panel"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], **kwargs)
        
        # Header
        self.header = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=50)
        self.header.pack(fill="x")
        self.header.pack_propagate(False)
        
        ctk.CTkLabel(
            self.header,
            text="🖥️ System Control",
            font=("Inter", 14, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(side="left", padx=15, pady=10)
        
        # Refresh button
        self.refresh_btn = ctk.CTkButton(
            self.header,
            text="↻ Refresh",
            width=90,
            font=("Inter", 11),
            fg_color=COLORS["bg_tertiary"],
            hover_color=COLORS["bg_card"],
            command=self._refresh
        )
        self.refresh_btn.pack(side="right", padx=15)
        
        # Content area with tabs
        self.tabview = ctk.CTkTabview(
            self,
            fg_color=COLORS["bg_primary"],
            segmented_button_fg_color=COLORS["bg_secondary"],
            segmented_button_selected_color=COLORS["accent_purple"],
            segmented_button_unselected_color=COLORS["bg_tertiary"],
            text_color=COLORS["text_primary"]
        )
        self.tabview.pack(fill="both", expand=True, padx=10, pady=10)
        
        # Create tabs
        self.tab_processes = self.tabview.add("Processes")
        self.tab_services = self.tabview.add("Services")
        self.tab_network = self.tabview.add("Network")
        self.tab_files = self.tabview.add("File Browser")
        
        self._setup_processes_tab()
        self._setup_services_tab()
        self._setup_network_tab()
        self._setup_files_tab()
        
        # Callbacks
        self.on_kill_process: Optional[Callable[[int], None]] = None
        self.on_refresh: Optional[Callable[[], None]] = None
    
    def _setup_processes_tab(self):
        """Setup processes tab"""
        # Toolbar
        toolbar = ctk.CTkFrame(self.tab_processes, fg_color="transparent")
        toolbar.pack(fill="x", padx=10, pady=(10, 5))
        
        self.process_search = ctk.CTkEntry(
            toolbar,
            placeholder_text="Search processes...",
            width=200,
            font=("Inter", 11),
            fg_color=COLORS["bg_tertiary"],
            border_color=COLORS["border"]
        )
        self.process_search.pack(side="left")
        
        ctk.CTkButton(
            toolbar,
            text="Kill Selected",
            width=100,
            font=("Inter", 11),
            fg_color=COLORS["danger"],
            hover_color="#b91c1c",
            command=self._kill_selected_process
        ).pack(side="right")
        
        # Process list
        self.process_list = ctk.CTkScrollableFrame(
            self.tab_processes,
            fg_color=COLORS["bg_secondary"],
            scrollbar_button_color=COLORS["bg_tertiary"]
        )
        self.process_list.pack(fill="both", expand=True, padx=10, pady=5)
        
        # Headers
        headers = ctk.CTkFrame(self.process_list, fg_color=COLORS["bg_card"], height=30)
        headers.pack(fill="x")
        headers.pack_propagate(False)
        
        ctk.CTkLabel(headers, text="PID", width=70, font=("Inter", 10, "bold")).pack(side="left", padx=5)
        ctk.CTkLabel(headers, text="Name", width=150, font=("Inter", 10, "bold")).pack(side="left", padx=5)
        ctk.CTkLabel(headers, text="CPU%", width=60, font=("Inter", 10, "bold")).pack(side="left", padx=5)
        ctk.CTkLabel(headers, text="Memory", width=80, font=("Inter", 10, "bold")).pack(side="left", padx=5)
        ctk.CTkLabel(headers, text="Status", width=80, font=("Inter", 10, "bold")).pack(side="left", padx=5)
        ctk.CTkLabel(headers, text="Action", width=80, font=("Inter", 10, "bold")).pack(side="left", padx=5)
        
        self.process_items = []
    
    def _setup_services_tab(self):
        """Setup services tab"""
        label = ctk.CTkLabel(
            self.tab_services,
            text="Service Management (coming in Phase 2)",
            font=("Inter", 12),
            text_color=COLORS["text_muted"]
        )
        label.pack(expand=True)
    
    def _setup_network_tab(self):
        """Setup network tab"""
        label = ctk.CTkLabel(
            self.tab_network,
            text="Network Control (coming in Phase 2)",
            font=("Inter", 12),
            text_color=COLORS["text_muted"]
        )
        label.pack(expand=True)
    
    def _setup_files_tab(self):
        """Setup file browser tab"""
        label = ctk.CTkLabel(
            self.tab_files,
            text="File Browser (coming in Phase 2)",
            font=("Inter", 12),
            text_color=COLORS["text_muted"]
        )
        label.pack(expand=True)
    
    def _refresh(self):
        """Refresh all data"""
        if self.on_refresh:
            self.on_refresh()
    
    def _kill_selected_process(self):
        """Kill selected process"""
        # Implementation in Phase 2
        pass
    
    def update_process_list(self, processes: List[Dict]):
        """Update process list display"""
        # Clear existing
        for item in self.process_items:
            item.destroy()
        self.process_items = []
        
        # Add process rows
        for proc in processes[:50]:  # Limit to 50 processes
            row = ctk.CTkFrame(self.process_list, fg_color="transparent", height=28)
            row.pack(fill="x", pady=1)
            row.pack_propagate(False)
            
            ctk.CTkLabel(row, text=str(proc.get("pid", "")), width=70, font=("Inter", 9)).pack(side="left", padx=5)
            ctk.CTkLabel(row, text=proc.get("name", "")[:20], width=150, font=("Inter", 9)).pack(side="left", padx=5)
            ctk.CTkLabel(row, text=f"{proc.get('cpu', 0):.1f}", width=60, font=("Inter", 9)).pack(side="left", padx=5)
            ctk.CTkLabel(row, text=self._format_bytes(proc.get("memory", 0)), width=80, font=("Inter", 9)).pack(side="left", padx=5)
            ctk.CTkLabel(row, text=proc.get("status", ""), width=80, font=("Inter", 9)).pack(side="left", padx=5)
            
            kill_btn = ctk.CTkButton(
                row,
                text="Kill",
                width=70,
                height=22,
                font=("Inter", 9),
                fg_color=COLORS["danger"],
                hover_color="#b91c1c",
                command=lambda pid=proc.get("pid"): self._kill_process(pid)
            )
            kill_btn.pack(side="left", padx=5)
            
            self.process_items.append(row)
    
    def _format_bytes(self, bytes_val: int) -> str:
        """Format bytes to human readable"""
        for unit in ['B', 'KB', 'MB', 'GB']:
            if bytes_val < 1024:
                return f"{bytes_val:.1f}{unit}"
            bytes_val /= 1024
        return f"{bytes_val:.1f}TB"
    
    def _kill_process(self, pid: int):
        """Kill process with confirmation"""
        if self.on_kill_process:
            self.on_kill_process(pid)


# =============================================================================
# SECURITY PANEL
# =============================================================================

class SecurityPanel(ctk.CTkFrame):
    """Security and access control panel"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], **kwargs)
        
        # Header
        self.header = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=50)
        self.header.pack(fill="x")
        self.header.pack_propagate(False)
        
        ctk.CTkLabel(
            self.header,
            text="🔒 Security Control",
            font=("Inter", 14, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(side="left", padx=15, pady=10)
        
        # Quick actions
        actions_frame = ctk.CTkFrame(self, fg_color="transparent")
        actions_frame.pack(fill="x", padx=10, pady=10)
        
        actions = [
            ("🚫 Ban IP", self._ban_ip, COLORS["danger"]),
            ("📋 Blacklist", self._show_blacklist, COLORS["accent_amber"]),
            ("🛡️ Scope", self._show_scope, COLORS["accent_teal"]),
            ("⚡ Lockdown", self._emergency_lockdown, COLORS["accent_red"]),
        ]
        
        for text, command, color in actions:
            ctk.CTkButton(
                actions_frame,
                text=text,
                width=120,
                font=("Inter", 11),
                fg_color=color,
                hover_color=COLORS["bg_card"],
                command=command
            ).pack(side="left", padx=5)
        
        # Security events log
        ctk.CTkLabel(
            self,
            text="Security Events",
            font=("Inter", 12, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(anchor="w", padx=15, pady=(15, 5))
        
        self.security_log = ctk.CTkScrollableFrame(
            self,
            fg_color=COLORS["bg_secondary"],
            height=200
        )
        self.security_log.pack(fill="x", padx=10, pady=5)
        
        # Add placeholder
        ctk.CTkLabel(
            self.security_log,
            text="Security events will appear here...",
            font=("Inter", 10),
            text_color=COLORS["text_muted"]
        ).pack(pady=20)
        
        # Callbacks
        self.on_ban_ip: Optional[Callable[[str], None]] = None
        self.on_lockdown: Optional[Callable[[], None]] = None
    
    def _ban_ip(self):
        """Show ban IP dialog"""
        dialog = ctk.CTkToplevel(self)
        dialog.title("Ban IP Address")
        dialog.geometry("400x200")
        dialog.configure(fg_color=COLORS["bg_primary"])
        dialog.grab_set()
        
        ctk.CTkLabel(
            dialog,
            text="Enter IP address to ban:",
            font=("Inter", 12),
            text_color=COLORS["text_primary"]
        ).pack(pady=(20, 10))
        
        ip_entry = ctk.CTkEntry(
            dialog,
            width=250,
            font=("Inter", 11),
            fg_color=COLORS["bg_tertiary"],
            border_color=COLORS["border"]
        )
        ip_entry.pack(pady=10)
        
        def do_ban():
            ip = ip_entry.get().strip()
            if ip and self.on_ban_ip:
                self.on_ban_ip(ip)
            dialog.destroy()
        
        btn_frame = ctk.CTkFrame(dialog, fg_color="transparent")
        btn_frame.pack(pady=20)
        
        ctk.CTkButton(
            btn_frame,
            text="Cancel",
            width=100,
            font=("Inter", 11),
            fg_color=COLORS["bg_tertiary"],
            command=dialog.destroy
        ).pack(side="left", padx=5)
        
        ctk.CTkButton(
            btn_frame,
            text="Ban IP",
            width=100,
            font=("Inter", 11),
            fg_color=COLORS["danger"],
            command=do_ban
        ).pack(side="left", padx=5)
    
    def _show_blacklist(self):
        """Show blacklist editor"""
        pass  # Phase 2
    
    def _show_scope(self):
        """Show scope rules"""
        pass  # Phase 2
    
    def _emergency_lockdown(self):
        """Emergency lockdown"""
        dialog = ctk.CTkToplevel(self)
        dialog.title("⚠️ EMERGENCY LOCKDOWN")
        dialog.geometry("500x300")
        dialog.configure(fg_color=COLORS["bg_primary"])
        dialog.grab_set()
        
        ctk.CTkLabel(
            dialog,
            text="⚠️ EMERGENCY LOCKDOWN",
            font=("Inter", 16, "bold"),
            text_color=COLORS["accent_red"]
        ).pack(pady=(30, 10))
        
        ctk.CTkLabel(
            dialog,
            text="This will disable all external access and capabilities.",
            font=("Inter", 11),
            text_color=COLORS["text_primary"]
        ).pack(pady=10)
        
        ctk.CTkLabel(
            dialog,
            text="Only manual recovery will restore functionality.",
            font=("Inter", 11),
            text_color=COLORS["accent_amber"]
        ).pack(pady=5)
        
        def do_lockdown():
            if self.on_lockdown:
                self.on_lockdown()
            dialog.destroy()
        
        btn_frame = ctk.CTkFrame(dialog, fg_color="transparent")
        btn_frame.pack(pady=30)
        
        ctk.CTkButton(
            btn_frame,
            text="Cancel",
            width=120,
            font=("Inter", 11),
            fg_color=COLORS["bg_tertiary"],
            command=dialog.destroy
        ).pack(side="left", padx=10)
        
        ctk.CTkButton(
            btn_frame,
            text="ACTIVATE LOCKDOWN",
            width=150,
            font=("Inter", 12, "bold"),
            fg_color=COLORS["accent_red"],
            hover_color="#991b1b",
            command=do_lockdown
        ).pack(side="left", padx=10)
    
    def add_security_event(self, event: str, level: str = "info"):
        """Add security event to log"""
        # Implementation in Phase 2
        pass


# =============================================================================
# IOT PANEL
# =============================================================================

class IoTPanel(ctk.CTkFrame):
    """IoT and automation control panel"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], **kwargs)
        
        # Header
        self.header = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=50)
        self.header.pack(fill="x")
        self.header.pack_propagate(False)
        
        ctk.CTkLabel(
            self.header,
            text="📡 IoT & Automation",
            font=("Inter", 14, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(side="left", padx=15, pady=10)
        
        # Device count
        self.device_count = ctk.CTkLabel(
            self.header,
            text="0 devices",
            font=("Inter", 11),
            text_color=COLORS["text_muted"]
        )
        self.device_count.pack(side="right", padx=15)
        
        # Content placeholder
        ctk.CTkLabel(
            self,
            text="IoT Device Control (coming in Phase 3)",
            font=("Inter", 14),
            text_color=COLORS["text_muted"]
        ).pack(expand=True)


# =============================================================================
# BRAIN PANEL
# =============================================================================

class BrainPanel(ctk.CTkFrame):
    """Kernel and brain control panel"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], **kwargs)
        
        # Header
        self.header = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=50)
        self.header.pack(fill="x")
        self.header.pack_propagate(False)
        
        ctk.CTkLabel(
            self.header,
            text="🧠 Brain & Kernel Control",
            font=("Inter", 14, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(side="left", padx=15, pady=10)
        
        # Create scrollable content
        self.content = ctk.CTkScrollableFrame(
            self,
            fg_color=COLORS["bg_primary"]
        )
        self.content.pack(fill="both", expand=True, padx=10, pady=10)
        
        # Trust Level Control
        self._create_trust_section()
        
        # LEP Parameters
        self._create_lep_section()
        
        # Capability Controls
        self._create_capability_section()
        
        # Brain Controls
        self._create_brain_section()
        
        # Callbacks
        self.on_trust_change: Optional[Callable[[int], None]] = None
        self.on_lep_change: Optional[Callable[[Dict], None]] = None
        self.on_capability_toggle: Optional[Callable[[str, bool], None]] = None
        self.on_training_toggle: Optional[Callable[[bool], None]] = None
        self.on_brain_reset: Optional[Callable[[], None]] = None
    
    def _create_trust_section(self):
        """Create trust level control section"""
        frame = ctk.CTkFrame(self.content, fg_color=COLORS["bg_secondary"], corner_radius=8)
        frame.pack(fill="x", padx=5, pady=10)
        
        ctk.CTkLabel(
            frame,
            text="Trust Level Override",
            font=("Inter", 12, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(anchor="w", padx=15, pady=(15, 10))
        
        ctk.CTkLabel(
            frame,
            text="Current trust level (0=Critical, 4=Sovereign)",
            font=("Inter", 10),
            text_color=COLORS["text_muted"]
        ).pack(anchor="w", padx=15)
        
        # Trust level buttons
        trust_frame = ctk.CTkFrame(frame, fg_color="transparent")
        trust_frame.pack(fill="x", padx=15, pady=10)
        
        self.trust_buttons = []
        for i in range(5):
            btn = ctk.CTkButton(
                trust_frame,
                text=f"T:{i}",
                width=60,
                height=35,
                font=("Inter", 11, "bold"),
                fg_color=COLORS["bg_tertiary"],
                command=lambda level=i: self._set_trust_level(level)
            )
            btn.pack(side="left", padx=3)
            self.trust_buttons.append(btn)
        
        self.current_trust_label = ctk.CTkLabel(
            frame,
            text="Current: TRUST_LIMITED (T:1)",
            font=("Inter", 10),
            text_color=COLORS["accent_teal"]
        )
        self.current_trust_label.pack(anchor="w", padx=15, pady=(0, 15))
    
    def _create_lep_section(self):
        """Create LEP parameters section"""
        frame = ctk.CTkFrame(self.content, fg_color=COLORS["bg_secondary"], corner_radius=8)
        frame.pack(fill="x", padx=5, pady=10)
        
        ctk.CTkLabel(
            frame,
            text="LEP (Law Enforcement Point) Parameters",
            font=("Inter", 12, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(anchor="w", padx=15, pady=(15, 5))
        
        ctk.CTkLabel(
            frame,
            text="Formula: score = priority × (reward - risk)",
            font=("Courier New", 10),
            text_color=COLORS["accent_cyan"]
        ).pack(anchor="w", padx=15, pady=(0, 10))
        
        # Sliders
        self.lep_sliders = {}
        lep_params = [
            ("veto_threshold", "Veto Threshold", 0.0, 1.0, 0.0),
            ("priority_weight", "Priority Weight", 0.0, 2.0, 1.0),
            ("reward_weight", "Reward Weight", 0.0, 2.0, 1.0),
            ("risk_weight", "Risk Weight", 0.0, 2.0, 1.0),
        ]
        
        for key, label, min_val, max_val, default in lep_params:
            row = ctk.CTkFrame(frame, fg_color="transparent")
            row.pack(fill="x", padx=15, pady=5)
            
            ctk.CTkLabel(row, text=label, width=120, font=("Inter", 10), anchor="w").pack(side="left")
            
            slider = ctk.CTkSlider(
                row,
                from_=min_val,
                to=max_val,
                number_of_steps=20,
                width=200,
                progress_color=COLORS["accent_purple"],
                button_color=COLORS["accent_purple"]
            )
            slider.set(default)
            slider.pack(side="left", padx=10)
            
            value_label = ctk.CTkLabel(row, text=f"{default:.2f}", width=50, font=("Inter", 10))
            value_label.pack(side="left")
            
            self.lep_sliders[key] = (slider, value_label)
            
            # Update label on slider change
            slider.configure(command=lambda v, lbl=value_label: lbl.configure(text=f"{float(v):.2f}"))
        
        # Apply button
        ctk.CTkButton(
            frame,
            text="Apply LEP Changes",
            width=150,
            font=("Inter", 11),
            fg_color=COLORS["accent_teal"],
            command=self._apply_lep_changes
        ).pack(anchor="w", padx=15, pady=(10, 15))
    
    def _create_capability_section(self):
        """Create capability controls section"""
        frame = ctk.CTkFrame(self.content, fg_color=COLORS["bg_secondary"], corner_radius=8)
        frame.pack(fill="x", padx=5, pady=10)
        
        ctk.CTkLabel(
            frame,
            text="Capability Controls",
            font=("Inter", 12, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(anchor="w", padx=15, pady=(15, 10))
        
        self.capabilities_frame = ctk.CTkFrame(frame, fg_color="transparent")
        self.capabilities_frame.pack(fill="x", padx=15, pady=5)
        
        # Placeholder - populated dynamically
        ctk.CTkLabel(
            self.capabilities_frame,
            text="Capabilities will be listed here when connected...",
            font=("Inter", 10),
            text_color=COLORS["text_muted"]
        ).pack(pady=10)
    
    def _create_brain_section(self):
        """Create brain controls section"""
        frame = ctk.CTkFrame(self.content, fg_color=COLORS["bg_secondary"], corner_radius=8)
        frame.pack(fill="x", padx=5, pady=10)
        
        ctk.CTkLabel(
            frame,
            text="Brain Controls",
            font=("Inter", 12, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(anchor="w", padx=15, pady=(15, 10))
        
        # Training mode toggle
        training_frame = ctk.CTkFrame(frame, fg_color="transparent")
        training_frame.pack(fill="x", padx=15, pady=5)
        
        ctk.CTkLabel(training_frame, text="Training Mode:", font=("Inter", 10)).pack(side="left")
        
        self.training_switch = ctk.CTkSwitch(
            training_frame,
            text="",
            width=50,
            progress_color=COLORS["accent_teal"],
            command=self._toggle_training
        )
        self.training_switch.pack(side="left", padx=10)
        ctk.CTkLabel(training_frame, text="Enable learning", font=("Inter", 10), text_color=COLORS["text_muted"]).pack(side="left")
        
        # Brain reset button
        ctk.CTkButton(
            frame,
            text="⚠️ Reset Brain Memory",
            width=180,
            font=("Inter", 11),
            fg_color=COLORS["danger"],
            hover_color="#b91c1c",
            command=self._reset_brain
        ).pack(anchor="w", padx=15, pady=(10, 15))
    
    def _set_trust_level(self, level: int):
        """Set trust level"""
        if self.on_trust_change:
            self.on_trust_change(level)
        self._update_trust_buttons(level)
    
    def _update_trust_buttons(self, active_level: int):
        """Update trust button styling"""
        for i, btn in enumerate(self.trust_buttons):
            if i == active_level:
                btn.configure(fg_color=COLORS["accent_purple"])
            else:
                btn.configure(fg_color=COLORS["bg_tertiary"])
        
        level_names = ["CRITICAL", "LOW", "MODERATE", "HIGH", "SOVEREIGN"]
        self.current_trust_label.configure(
            text=f"Current: TRUST_{level_names[active_level]} (T:{active_level})"
        )
    
    def _apply_lep_changes(self):
        """Apply LEP parameter changes"""
        params = {}
        for key, (slider, _) in self.lep_sliders.items():
            params[key] = slider.get()
        
        if self.on_lep_change:
            self.on_lep_change(params)
    
    def _toggle_training(self):
        """Toggle training mode"""
        enabled = self.training_switch.get()
        if self.on_training_toggle:
            self.on_training_toggle(enabled)
    
    def _reset_brain(self):
        """Reset brain memory with confirmation"""
        dialog = ctk.CTkToplevel(self)
        dialog.title("⚠️ Reset Brain Memory")
        dialog.geometry("500x300")
        dialog.configure(fg_color=COLORS["bg_primary"])
        dialog.grab_set()
        
        ctk.CTkLabel(
            dialog,
            text="⚠️ WARNING: Brain Memory Reset",
            font=("Inter", 16, "bold"),
            text_color=COLORS["accent_red"]
        ).pack(pady=(30, 10))
        
        ctk.CTkLabel(
            dialog,
            text="This will erase all learned patterns and experiences.",
            font=("Inter", 11),
            text_color=COLORS["text_primary"]
        ).pack(pady=10)
        
        ctk.CTkLabel(
            dialog,
            text="The brain will restart with factory defaults.",
            font=("Inter", 11),
            text_color=COLORS["accent_amber"]
        ).pack(pady=5)
        
        ctk.CTkLabel(
            dialog,
            text="This action cannot be undone.",
            font=("Inter", 11, "bold"),
            text_color=COLORS["accent_red"]
        ).pack(pady=5)
        
        def do_reset():
            if self.on_brain_reset:
                self.on_brain_reset()
            dialog.destroy()
        
        btn_frame = ctk.CTkFrame(dialog, fg_color="transparent")
        btn_frame.pack(pady=30)
        
        ctk.CTkButton(
            btn_frame,
            text="Cancel",
            width=120,
            font=("Inter", 11),
            fg_color=COLORS["bg_tertiary"],
            command=dialog.destroy
        ).pack(side="left", padx=10)
        
        ctk.CTkButton(
            btn_frame,
            text="RESET BRAIN",
            width=150,
            font=("Inter", 12, "bold"),
            fg_color=COLORS["accent_red"],
            hover_color="#991b1b",
            command=do_reset
        ).pack(side="left", padx=10)
    
    def update_capabilities(self, capabilities: List[Dict]):
        """Update capability list"""
        # Clear existing
        for widget in self.capabilities_frame.winfo_children():
            widget.destroy()
        
        # Add capability toggles
        for cap in capabilities:
            cap_id = cap.get("id", "unknown")
            cap_name = cap.get("name", cap_id)
            enabled = cap.get("enabled", True)
            
            row = ctk.CTkFrame(self.capabilities_frame, fg_color="transparent")
            row.pack(fill="x", pady=2)
            
            switch = ctk.CTkSwitch(
                row,
                text=cap_name,
                font=("Inter", 10),
                progress_color=COLORS["accent_teal"]
            )
            if enabled:
                switch.select()
            switch.configure(command=lambda c=cap_id, s=switch: self._toggle_capability(c, s.get()))
            switch.pack(side="left")


# =============================================================================
# STATUS PANEL
# =============================================================================

class StatusPanel(ctk.CTkFrame):
    """System status dashboard"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], **kwargs)
        
        # Header
        self.header = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=50)
        self.header.pack(fill="x")
        self.header.pack_propagate(False)
        
        ctk.CTkLabel(
            self.header,
            text="📊 System Status",
            font=("Inter", 14, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(side="left", padx=15, pady=10)
        
        # Content grid
        self.content = ctk.CTkFrame(self, fg_color="transparent")
        self.content.pack(fill="both", expand=True, padx=10, pady=10)
        self.content.grid_columnconfigure(0, weight=1)
        self.content.grid_columnconfigure(1, weight=1)
        
        # Health status card
        self._create_health_card()
        
        # Metrics card
        self._create_metrics_card()
        
        # Statistics card
        self._create_stats_card()
        
        # Hardware card
        self._create_hardware_card()
    
    def _create_health_card(self):
        """Create health status card"""
        card = ctk.CTkFrame(self.content, fg_color=COLORS["bg_secondary"], corner_radius=8)
        card.grid(row=0, column=0, padx=5, pady=5, sticky="nsew")
        
        ctk.CTkLabel(
            card,
            text="Health Status",
            font=("Inter", 12, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(anchor="w", padx=15, pady=(15, 10))
        
        self.health_indicator = ctk.CTkLabel(
            card,
            text="● UNKNOWN",
            font=("Inter", 14, "bold"),
            text_color=COLORS["text_muted"]
        )
        self.health_indicator.pack(anchor="w", padx=15)
        
        self.state_label = ctk.CTkLabel(
            card,
            text="State: -",
            font=("Inter", 10),
            text_color=COLORS["text_muted"]
        )
        self.state_label.pack(anchor="w", padx=15, pady=5)
        
        self.uptime_label = ctk.CTkLabel(
            card,
            text="Uptime: -",
            font=("Inter", 10),
            text_color=COLORS["text_muted"]
        )
        self.uptime_label.pack(anchor="w", padx=15)
    
    def _create_metrics_card(self):
        """Create consciousness metrics card"""
        card = ctk.CTkFrame(self.content, fg_color=COLORS["bg_secondary"], corner_radius=8)
        card.grid(row=0, column=1, padx=5, pady=5, sticky="nsew")
        
        ctk.CTkLabel(
            card,
            text="Consciousness Metrics",
            font=("Inter", 12, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(anchor="w", padx=15, pady=(15, 10))
        
        self.metric_labels = {}
        metrics = [
            ("Φ (Phi)", "phi"),
            ("MCAI", "mcai"),
            ("GWS", "gws"),
            ("WMC", "wmc"),
            ("BCI", "bci"),
            ("TCS", "tcs"),
        ]
        
        for label, key in metrics:
            row = ctk.CTkFrame(card, fg_color="transparent")
            row.pack(fill="x", padx=15, pady=2)
            
            ctk.CTkLabel(row, text=label, width=80, font=("Inter", 10), anchor="w").pack(side="left")
            
            value_label = ctk.CTkLabel(row, text="0.00", width=50, font=("Inter", 10, "bold"))
            value_label.pack(side="left")
            
            self.metric_labels[key] = value_label
    
    def _create_stats_card(self):
        """Create statistics card"""
        card = ctk.CTkFrame(self.content, fg_color=COLORS["bg_secondary"], corner_radius=8)
        card.grid(row=1, column=0, padx=5, pady=5, sticky="nsew")
        
        ctk.CTkLabel(
            card,
            text="Kernel Statistics",
            font=("Inter", 12, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(anchor="w", padx=15, pady=(15, 10))
        
        self.stats_labels = {}
        stats = [
            ("Approved Actions", "approved"),
            ("Blocked Actions", "blocked"),
            ("Capabilities", "capabilities"),
            ("Warden Health", "warden_healthy"),
        ]
        
        for label, key in stats:
            row = ctk.CTkFrame(card, fg_color="transparent")
            row.pack(fill="x", padx=15, pady=2)
            
            ctk.CTkLabel(row, text=label + ":", font=("Inter", 10), anchor="w").pack(side="left")
            
            value_label = ctk.CTkLabel(row, text="-", width=80, font=("Inter", 10, "bold"))
            value_label.pack(side="right")
            
            self.stats_labels[key] = value_label
    
    def _create_hardware_card(self):
        """Create hardware status card"""
        card = ctk.CTkFrame(self.content, fg_color=COLORS["bg_secondary"], corner_radius=8)
        card.grid(row=1, column=1, padx=5, pady=5, sticky="nsew")
        
        ctk.CTkLabel(
            card,
            text="Hardware Status",
            font=("Inter", 12, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(anchor="w", padx=15, pady=(15, 10))
        
        self.hardware_label = ctk.CTkLabel(
            card,
            text="Hardware guard: Not initialized",
            font=("Inter", 10),
            text_color=COLORS["text_muted"]
        )
        self.hardware_label.pack(anchor="w", padx=15)
    
    def update_health(self, health_data: Dict):
        """Update health status display"""
        status = health_data.get("status", "unknown")
        state = health_data.get("state", "Unknown")
        uptime = health_data.get("uptime_secs", 0)
        
        if status == "healthy":
            color = COLORS["accent_teal"]
            status_text = "● HEALTHY"
        elif status == "degraded":
            color = COLORS["accent_amber"]
            status_text = "● DEGRADED"
        else:
            color = COLORS["accent_red"]
            status_text = "● ERROR"
        
        self.health_indicator.configure(text=status_text, text_color=color)
        self.state_label.configure(text=f"State: {state}")
        
        hours = uptime // 3600
        minutes = (uptime % 3600) // 60
        self.uptime_label.configure(text=f"Uptime: {hours}h {minutes}m")
    
    def update_metrics(self, metrics: Dict):
        """Update consciousness metrics display"""
        for key, label in self.metric_labels.items():
            value = metrics.get(key, 0.0)
            label.configure(text=f"{value:.2f}")
    
    def update_stats(self, stats: Dict):
        """Update kernel statistics"""
        for key, label in self.stats_labels.items():
            value = stats.get(key, "-")
            if isinstance(value, bool):
                value = "✓" if value else "✗"
            label.configure(text=str(value))


# =============================================================================
# LOGS PANEL
# =============================================================================

class LogsPanel(ctk.CTkFrame):
    """System logs viewer"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], **kwargs)
        
        # Header
        self.header = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=50)
        self.header.pack(fill="x")
        self.header.pack_propagate(False)
        
        ctk.CTkLabel(
            self.header,
            text="📝 System Logs",
            font=("Inter", 14, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(side="left", padx=15, pady=10)
        
        # Filter controls
        filter_frame = ctk.CTkFrame(self.header, fg_color="transparent")
        filter_frame.pack(side="right", padx=10)
        
        self.level_filter = ctk.CTkOptionMenu(
            filter_frame,
            values=["All", "INFO", "WARN", "ERROR", "CRITICAL"],
            width=100,
            font=("Inter", 10),
            fg_color=COLORS["bg_tertiary"],
            button_color=COLORS["bg_card"]
        )
        self.level_filter.pack(side="left", padx=5)
        self.level_filter.set("All")
        
        ctk.CTkButton(
            filter_frame,
            text="Refresh",
            width=70,
            font=("Inter", 10),
            fg_color=COLORS["bg_tertiary"],
            command=self._refresh_logs
        ).pack(side="left", padx=5)
        
        # Log content
        self.log_text = ctk.CTkTextbox(
            self,
            fg_color=COLORS["bg_secondary"],
            text_color=COLORS["text_primary"],
            font=("Courier New", 10),
            wrap="none",
            activate_scrollbars=True
        )
        self.log_text.pack(fill="both", expand=True, padx=10, pady=10)
        
        self.on_refresh: Optional[Callable[[], None]] = None
    
    def _refresh_logs(self):
        """Refresh logs"""
        if self.on_refresh:
            self.on_refresh()
    
    def add_log_entry(self, entry: str, level: str = "INFO"):
        """Add log entry"""
        timestamp = datetime.now().strftime("%H:%M:%S")
        
        # Color coding
        color_map = {
            "INFO": COLORS["text_primary"],
            "WARN": COLORS["accent_amber"],
            "ERROR": COLORS["accent_red"],
            "CRITICAL": COLORS["accent_red"],
        }
        
        formatted = f"[{timestamp}] [{level}] {entry}\n"
        
        self.log_text.insert("end", formatted)
        self.log_text.see("end")
    
    def clear_logs(self):
        """Clear all logs"""
        self.log_text.delete("1.0", "end")


# =============================================================================
# SETTINGS PANEL
# =============================================================================

class SettingsPanel(ctk.CTkFrame):
    """Settings and configuration panel"""
    
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], **kwargs)
        
        # Header
        self.header = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=50)
        self.header.pack(fill="x")
        self.header.pack_propagate(False)
        
        ctk.CTkLabel(
            self.header,
            text="⚙️ Settings",
            font=("Inter", 14, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(side="left", padx=15, pady=10)
        
        # Content
        self.content = ctk.CTkScrollableFrame(self, fg_color=COLORS["bg_primary"])
        self.content.pack(fill="both", expand=True, padx=10, pady=10)
        
        # Connection settings
        self._create_connection_settings()
        
        # Appearance settings
        self._create_appearance_settings()
    
    def _create_connection_settings(self):
        """Create connection settings section"""
        frame = ctk.CTkFrame(self.content, fg_color=COLORS["bg_secondary"], corner_radius=8)
        frame.pack(fill="x", pady=10)
        
        ctk.CTkLabel(
            frame,
            text="Connection Settings",
            font=("Inter", 12, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(anchor="w", padx=15, pady=(15, 10))
        
        # ZMQ ports
        row1 = ctk.CTkFrame(frame, fg_color="transparent")
        row1.pack(fill="x", padx=15, pady=5)
        
        ctk.CTkLabel(row1, text="Chat Port:", width=100, font=("Inter", 10)).pack(side="left")
        self.chat_port = ctk.CTkEntry(row1, width=80, font=("Inter", 10))
        self.chat_port.pack(side="left")
        self.chat_port.insert(0, str(CHAT_PORT))
        
        row2 = ctk.CTkFrame(frame, fg_color="transparent")
        row2.pack(fill="x", padx=15, pady=5)
        
        ctk.CTkLabel(row2, text="Metrics Port:", width=100, font=("Inter", 10)).pack(side="left")
        self.metrics_port = ctk.CTkEntry(row2, width=80, font=("Inter", 10))
        self.metrics_port.pack(side="left")
        self.metrics_port.insert(0, str(METRICS_PORT))
        
        row3 = ctk.CTkFrame(frame, fg_color="transparent")
        row3.pack(fill="x", padx=15, pady=5)
        
        ctk.CTkLabel(row3, text="HTTP Port:", width=100, font=("Inter", 10)).pack(side="left")
        self.http_port = ctk.CTkEntry(row3, width=80, font=("Inter", 10))
        self.http_port.pack(side="left")
        self.http_port.insert(0, str(DAEMON_HTTP_PORT))
        
        # Apply button
        ctk.CTkButton(
            frame,
            text="Apply & Reconnect",
            width=150,
            font=("Inter", 11),
            fg_color=COLORS["accent_teal"],
            command=self._apply_connection_settings
        ).pack(anchor="w", padx=15, pady=(10, 15))
    
    def _create_appearance_settings(self):
        """Create appearance settings section"""
        frame = ctk.CTkFrame(self.content, fg_color=COLORS["bg_secondary"], corner_radius=8)
        frame.pack(fill="x", pady=10)
        
        ctk.CTkLabel(
            frame,
            text="Appearance",
            font=("Inter", 12, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(anchor="w", padx=15, pady=(15, 10))
        
        # Theme mode
        row = ctk.CTkFrame(frame, fg_color="transparent")
        row.pack(fill="x", padx=15, pady=5)
        
        ctk.CTkLabel(row, text="Theme:", width=100, font=("Inter", 10)).pack(side="left")
        
        self.theme_mode = ctk.CTkOptionMenu(
            row,
            values=["Dark", "Light", "System"],
            width=120,
            font=("Inter", 10),
            command=self._change_theme
        )
        self.theme_mode.pack(side="left")
        self.theme_mode.set("Dark")
    
    def _apply_connection_settings(self):
        """Apply connection settings"""
        global CHAT_PORT, METRICS_PORT, DAEMON_HTTP_PORT
        
        try:
            CHAT_PORT = int(self.chat_port.get())
            METRICS_PORT = int(self.metrics_port.get())
            DAEMON_HTTP_PORT = int(self.http_port.get())
            print(f"[Settings] Updated ports: Chat={CHAT_PORT}, Metrics={METRICS_PORT}, HTTP={DAEMON_HTTP_PORT}")
            print("[Settings] Restart the GUI to apply changes")
        except ValueError:
            print("[Settings] Invalid port number")
    
    def _change_theme(self, mode: str):
        """Change theme mode"""
        ctk.set_appearance_mode(mode.lower())


# =============================================================================
# MAIN APPLICATION
# =============================================================================

class ITHERISControlCenter(ctk.CTk):
    """Main ITHERIS Control Center Application"""
    
    def __init__(self):
        super().__init__()
        
        self.title("ITHERIS Control Center v3.0")
        self.geometry("1200x800")
        self.configure(fg_color=COLORS["bg_primary"])
        self.minsize(1000, 700)
        
        # Initialize clients
        self.zmq_client: Optional[ITHERISZMQClient] = None
        self.api_client: Optional[ItherisAPIClient] = None
        self.wake_engine: Optional[WakeWordEngine] = None
        
        # State
        self.pending_msg_id: Optional[str] = None
        self.current_view = "chat"
        self.is_connected = False
        
        # Polling threads
        self._stop_polling = threading.Event()
        self._polling_threads: List[threading.Thread] = []
        
        # Build UI
        self._build_ui()
        
        # Connect to daemon
        self._connect()
        
        # Start polling
        self._start_polling()
    
    def _build_ui(self):
        """Build the main UI"""
        # Main container
        self.main_frame = ctk.CTkFrame(self, fg_color=COLORS["bg_primary"])
        self.main_frame.pack(fill="both", expand=True)
        
        # Navigation sidebar
        self.sidebar = NavSidebar(self.main_frame, on_navigate=self._on_navigate)
        self.sidebar.pack(side="left", fill="y")
        
        # Divider
        divider = ctk.CTkFrame(self.main_frame, fg_color=COLORS["border"], width=1)
        divider.pack(side="left", fill="y")
        
        # Content area
        self.content_frame = ctk.CTkFrame(self.main_frame, fg_color=COLORS["bg_primary"])
        self.content_frame.pack(side="left", fill="both", expand=True)
        
        # Create all panels
        self.panels: Dict[str, ctk.CTkFrame] = {}
        
        # Chat panel
        self.panels["chat"] = ChatPanel(self.content_frame)
        self.panels["chat"].on_send = self._on_user_send
        self.panels["chat"].on_command = self._on_chat_command
        
        # System panel
        self.panels["system"] = SystemControlPanel(self.content_frame)
        self.panels["system"].on_kill_process = self._kill_process
        self.panels["system"].on_refresh = self._refresh_system
        
        # Security panel
        self.panels["security"] = SecurityPanel(self.content_frame)
        self.panels["security"].on_ban_ip = self._ban_ip
        self.panels["security"].on_lockdown = self._emergency_lockdown
        
        # IoT panel
        self.panels["iot"] = IoTPanel(self.content_frame)
        
        # Brain panel
        self.panels["brain"] = BrainPanel(self.content_frame)
        self.panels["brain"].on_trust_change = self._set_trust_level
        self.panels["brain"].on_lep_change = self._update_lep
        self.panels["brain"].on_brain_reset = self._reset_brain
        
        # Status panel
        self.panels["status"] = StatusPanel(self.content_frame)
        
        # Logs panel
        self.panels["logs"] = LogsPanel(self.content_frame)
        self.panels["logs"].on_refresh = self._refresh_logs
        
        # Settings panel
        self.panels["settings"] = SettingsPanel(self.content_frame)
        
        # Show default panel
        self._show_panel("chat")
        
        # Status bar
        self.status_bar = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], height=30)
        self.status_bar.pack(fill="x", side="bottom")
        self.status_bar.pack_propagate(False)
        
        self.status_label = ctk.CTkLabel(
            self.status_bar,
            text="Initializing...",
            font=("Inter", 10),
            text_color=COLORS["text_muted"]
        )
        self.status_label.pack(side="left", padx=15)
        
        self.session_label = ctk.CTkLabel(
            self.status_bar,
            text="",
            font=("Inter", 10),
            text_color=COLORS["text_muted"]
        )
        self.session_label.pack(side="right", padx=15)
    
    def _show_panel(self, panel_name: str):
        """Show selected panel, hide others"""
        for name, panel in self.panels.items():
            if name == panel_name:
                panel.pack(fill="both", expand=True)
            else:
                panel.pack_forget()
    
    def _on_navigate(self, view: str):
        """Handle navigation"""
        self.current_view = view
        self._show_panel(view)
    
    def _connect(self):
        """Connect to ITHERIS daemon"""
        try:
            # Initialize ZMQ client
            self.zmq_client = ITHERISZMQClient()
            self.zmq_client.on_response = self._on_response
            self.zmq_client.on_approval = self._on_approval
            self.zmq_client.on_metrics = self._on_metrics
            self.zmq_client.on_error = self._on_error
            
            # Initialize API client
            if API_CLIENT_AVAILABLE:
                self.api_client = get_api_client(f"http://localhost:{DAEMON_HTTP_PORT}")
                self.api_client.add_health_listener(self._on_connection_change)
                self.api_client.start_health_monitor()
            
            # Initialize wake word
            self._init_wake_word()
            
            self.is_connected = True
            self.sidebar.set_connected(True)
            
            # Welcome message
            self._add_system_message(
                "Connected to ITHERIS.\n"
                "Use the sidebar to navigate between Chat, System Control, Security, IoT, Brain, Status, Logs, and Settings.\n"
                "Type /help for available commands."
            )
            
            self.status_label.configure(text="Connected to ITHERIS daemon", text_color=COLORS["accent_teal"])
            if self.zmq_client:
                self.session_label.configure(text=f"Session: {self.zmq_client.session}")
            
            # Initial data load
            self._refresh_system()
            
        except Exception as e:
            self.is_connected = False
            self.sidebar.set_connected(False)
            self._add_system_message(f"Could not connect: {e}\nMake sure the daemon is running.")
            self.status_label.configure(text="Offline - daemon not running", text_color=COLORS["accent_red"])
    
    def _on_connection_change(self, connected: bool):
        """Handle connection state change"""
        self.is_connected = connected
        self.sidebar.set_connected(connected)
        
        if connected:
            self.status_label.configure(text="Connected", text_color=COLORS["accent_teal"])
        else:
            self.status_label.configure(text="Disconnected", text_color=COLORS["accent_red"])
    
    def _init_wake_word(self):
        """Initialize wake word detection"""
        def on_wake_command(text: str):
            self.after(0, lambda: self._on_user_send(text))
        
        self.wake_engine = WakeWordEngine(on_command_callback=on_wake_command)
        self.wake_engine.start()
    
    def _on_user_send(self, text: str):
        """Handle user message"""
        ts = datetime.now().strftime("%H:%M:%S")
        self.panels["chat"].add_message(ChatEntry("user", text, ts))
        self.panels["chat"].set_thinking(True)
        self.status_label.configure(text="Processing...")
        
        if self.zmq_client:
            self.pending_msg_id = self.zmq_client.send(text)
        else:
            self.after(500, lambda: self._add_system_message("Not connected to daemon."))
            self.panels["chat"].set_thinking(False)
    
    def _on_chat_command(self, command: str):
        """Handle chat commands"""
        parts = command[1:].split()
        cmd = parts[0].lower() if parts else ""
        args = parts[1:] if len(parts) > 1 else []
        
        if cmd == "help":
            help_text = """Available commands:
/capability <name> [params] - Execute a capability
/status - Show system status
/logs [n] - Show last n log entries
/help - Show this help message"""
            self._add_system_message(help_text)
        
        elif cmd == "status":
            self._show_panel("status")
            self._refresh_system()
        
        elif cmd == "logs":
            self._show_panel("logs")
            limit = int(args[0]) if args and args[0].isdigit() else 50
            self._refresh_logs(limit)
        
        elif cmd == "capability":
            if not args:
                self._add_system_message("Usage: /capability <name> [json_params]")
                return
            
            cap_name = args[0]
            params = {}
            if len(args) > 1:
                try:
                    params = json.loads(" ".join(args[1:]))
                except json.JSONDecodeError:
                    self._add_system_message("Invalid JSON parameters")
                    return
            
            if self.zmq_client:
                self.zmq_client.send_capability_request(cap_name, params)
                self._add_system_message(f"Executing capability: {cap_name}")
            else:
                self._add_system_message("Not connected")
        
        else:
            self._add_system_message(f"Unknown command: {cmd}. Type /help for available commands.")
    
    def _on_response(self, data: dict):
        """Handle ZMQ response"""
        self.after(0, lambda: self._handle_response(data))
    
    def _handle_response(self, data: dict):
        """Process response data"""
        ts = datetime.now().strftime("%H:%M:%S")
        self.panels["chat"].add_message(ChatEntry(
            role="itheris",
            content=data.get("content", ""),
            timestamp=ts,
            metadata={
                "kernel_decision": data.get("kernel_decision", ""),
                "trust_level": data.get("trust_level", ""),
                "risk_score": data.get("risk_score", 0.0),
            }
        ))
        self.panels["chat"].set_thinking(False)
        self.status_label.configure(text="Ready", text_color=COLORS["accent_teal"])
    
    def _on_approval(self, data: dict):
        """Handle approval request"""
        self.after(0, lambda: self._show_approval(data))
    
    def _show_approval(self, data: dict):
        """Show approval dialog"""
        def on_decision(proposal_id: str, approved: bool):
            if self.zmq_client:
                self.zmq_client.approve(proposal_id, approved)
            ts = datetime.now().strftime("%H:%M:%S")
            decision = "Approved" if approved else "Denied"
            self.panels["chat"].add_message(ChatEntry(
                role="kernel",
                content=f"You {decision.lower()} proposal {proposal_id[:10]}",
                timestamp=ts
            ))
        
        # Create approval dialog
        dialog = ctk.CTkToplevel(self)
        dialog.title("Kernel Approval Required")
        dialog.geometry("500x400")
        dialog.configure(fg_color=COLORS["bg_primary"])
        dialog.grab_set()
        
        risk = data.get("risk_score", 0.0)
        action = data.get("action", "unknown")
        desc = data.get("description", "")
        pid = data.get("proposal_id", "")
        
        risk_color = COLORS["accent_red"] if risk > 0.05 else COLORS["accent_amber"] if risk > 0.02 else COLORS["accent_teal"]
        
        ctk.CTkLabel(
            dialog,
            text="Action Requires Approval",
            font=("Inter", 14, "bold"),
            text_color=COLORS["text_primary"]
        ).pack(pady=(20, 5))
        
        ctk.CTkLabel(
            dialog,
            text=f"Proposal: {pid[:12]}",
            font=("Inter", 10),
            text_color=COLORS["text_muted"]
        ).pack()
        
        # Risk frame
        risk_frame = ctk.CTkFrame(dialog, fg_color=COLORS["bg_secondary"], corner_radius=8)
        risk_frame.pack(fill="x", padx=20, pady=15)
        
        ctk.CTkLabel(
            risk_frame,
            text=f"Risk Score: {risk:.4f}",
            font=("Inter", 12, "bold"),
            text_color=risk_color
        ).pack(pady=10)
        
        ctk.CTkLabel(
            risk_frame,
            text=f"Action: {action}",
            font=("Inter", 11),
            text_color=COLORS["text_primary"]
        ).pack()
        
        # Description
        desc_frame = ctk.CTkFrame(dialog, fg_color=COLORS["bg_tertiary"], corner_radius=6)
        desc_frame.pack(fill="x", padx=20, pady=10)
        
        ctk.CTkLabel(
            desc_frame,
            text=desc,
            wraplength=450,
            justify="left",
            font=("Inter", 10),
            text_color=COLORS["text_muted"]
        ).pack(padx=10, pady=10)
        
        # Buttons
        btn_frame = ctk.CTkFrame(dialog, fg_color="transparent")
        btn_frame.pack(pady=20)
        
        ctk.CTkButton(
            btn_frame,
            text="Deny",
            width=120,
            fg_color=COLORS["danger"],
            hover_color="#b91c1c",
            font=("Inter", 12, "bold"),
            command=lambda: [on_decision(pid, False), dialog.destroy()]
        ).pack(side="left", padx=10)
        
        ctk.CTkButton(
            btn_frame,
            text="Approve",
            width=120,
            fg_color=COLORS["accent_teal"],
            hover_color="#16a34a",
            font=("Inter", 12, "bold"),
            command=lambda: [on_decision(pid, True), dialog.destroy()]
        ).pack(side="left", padx=10)
    
    def _on_metrics(self, data: dict):
        """Handle metrics update"""
        self.after(0, lambda: self.panels["status"].update_metrics(data))
    
    def _on_error(self, data: dict):
        """Handle error"""
        self.after(0, lambda: self._add_system_message(f"Error: {data.get('error', 'unknown')}"))
    
    def _add_system_message(self, text: str):
        """Add system message to chat"""
        ts = datetime.now().strftime("%H:%M:%S")
        self.panels["chat"].add_message(ChatEntry("system", text, ts))
    
    # =================================================================
    # SYSTEM CONTROL HANDLERS
    # =================================================================
    
    def _refresh_system(self):
        """Refresh system data"""
        if not self.is_connected or not self.api_client:
            return
        
        # Get status
        response = self.api_client.get_status(extended=True)
        if response.success and response.data:
            self.panels["status"].update_health(response.data)
            
            # Update stats if available
            if "kernel_stats" in response.data:
                self.panels["status"].update_stats(response.data["kernel_stats"])
        
        # Get processes (local if psutil available)
        if PSUTIL_AVAILABLE:
            processes = []
            for proc in psutil.process_iter(['pid', 'name', 'cpu_percent', 'memory_info', 'status']):
                try:
                    info = proc.info
                    processes.append({
                        "pid": info["pid"],
                        "name": info["name"],
                        "cpu": info["cpu_percent"] or 0.0,
                        "memory": info["memory_info"].rss if info["memory_info"] else 0,
                        "status": info["status"]
                    })
                except (psutil.NoSuchProcess, psutil.AccessDenied):
                    pass
            
            # Sort by CPU usage
            processes.sort(key=lambda x: x["cpu"], reverse=True)
            self.panels["system"].update_process_list(processes)
        
        # Get capabilities
        cap_response = self.api_client.get_capabilities()
        if cap_response.success and cap_response.data:
            caps = cap_response.data.get("capabilities", [])
            self.panels["brain"].update_capabilities(caps)
    
    def _kill_process(self, pid: int):
        """Kill process with confirmation"""
        if not self.is_connected:
            return
        
        dialog = ctk.CTkToplevel(self)
        dialog.title("Confirm Kill Process")
        dialog.geometry("400x200")
        dialog.configure(fg_color=COLORS["bg_primary"])
        dialog.grab_set()
        
        ctk.CTkLabel(
            dialog,
            text=f"Kill process {pid}?",
            font=("Inter", 14, "bold"),
            text_color=COLORS["accent_red"]
        ).pack(pady=(30, 10))
        
        def do_kill():
            if self.api_client:
                response = self.api_client.kill_process(pid)
                if response.success:
                    self._add_system_message(f"Process {pid} killed")
                else:
                    self._add_system_message(f"Failed to kill process {pid}: {response.error}")
            dialog.destroy()
        
        btn_frame = ctk.CTkFrame(dialog, fg_color="transparent")
        btn_frame.pack(pady=20)
        
        ctk.CTkButton(
            btn_frame,
            text="Cancel",
            width=100,
            fg_color=COLORS["bg_tertiary"],
            command=dialog.destroy
        ).pack(side="left", padx=10)
        
        ctk.CTkButton(
            btn_frame,
            text="Kill Process",
            width=120,
            fg_color=COLORS["danger"],
            command=do_kill
        ).pack(side="left", padx=10)
    
    # =================================================================
    # SECURITY HANDLERS
    # =================================================================
    
    def _ban_ip(self, ip: str):
        """Ban IP address"""
        if not self.is_connected or not self.api_client:
            return
        
        response = self.api_client.ban_ip(ip)
        if response.success:
            self._add_system_message(f"IP {ip} banned successfully")
            self.panels["logs"].add_log_entry(f"Banned IP: {ip}", "WARN")
        else:
            self._add_system_message(f"Failed to ban IP {ip}: {response.error}")
    
    def _emergency_lockdown(self):
        """Activate emergency lockdown"""
        if not self.is_connected or not self.api_client:
            return
        
        # Trigger recovery mode as lockdown
        response = self.api_client.trigger_recovery("Emergency lockdown activated from GUI")
        if response.success:
            self._add_system_message("⚠️ EMERGENCY LOCKDOWN ACTIVATED")
            self.panels["logs"].add_log_entry("Emergency lockdown activated", "CRITICAL")
        else:
            self._add_system_message(f"Lockdown failed: {response.error}")
    
    # =================================================================
    # BRAIN HANDLERS
    # =================================================================
    
    def _set_trust_level(self, level: int):
        """Set trust level"""
        if not self.is_connected or not self.api_client:
            return
        
        response = self.api_client.set_trust_level(level)
        if response.success:
            self._add_system_message(f"Trust level set to T:{level}")
        else:
            self._add_system_message(f"Failed to set trust level: {response.error}")
    
    def _update_lep(self, params: Dict):
        """Update LEP parameters"""
        if not self.is_connected or not self.api_client:
            return
        
        response = self.api_client.update_lep_params(**params)
        if response.success:
            self._add_system_message("LEP parameters updated")
        else:
            self._add_system_message(f"Failed to update LEP: {response.error}")
    
    def _reset_brain(self):
        """Reset brain memory"""
        if not self.is_connected or not self.api_client:
            return
        
        response = self.api_client.reset_brain_memory(confirm=True)
        if response.success:
            self._add_system_message("⚠️ Brain memory reset completed")
            self.panels["logs"].add_log_entry("Brain memory reset", "CRITICAL")
        else:
            self._add_system_message(f"Brain reset failed: {response.error}")
    
    # =================================================================
    # LOGS HANDLERS
    # =================================================================
    
    def _refresh_logs(self, limit: int = 50):
        """Refresh logs"""
        if not self.is_connected or not self.api_client:
            return
        
        self.panels["logs"].clear_logs()
        
        response = self.api_client.get_decision_log(limit=limit)
        if response.success and response.data:
            log_entries = response.data.get("log", [])
            for entry in log_entries:
                approved = "APPROVED" if entry.get("approved") else "DENIED"
                action = entry.get("action_type", "unknown")
                self.panels["logs"].add_log_entry(f"{action} - {approved}", "INFO")
    
    # =================================================================
    # POLLING
    # =================================================================
    
    def _start_polling(self):
        """Start background polling threads"""
        # Health check polling
        health_thread = threading.Thread(target=self._poll_health, daemon=True)
        health_thread.start()
        self._polling_threads.append(health_thread)
    
    def _poll_health(self):
        """Poll system health periodically"""
        while not self._stop_polling.is_set():
            if self.is_connected and self.api_client:
                try:
                    response = self.api_client.get_status(extended=True)
                    if response.success and response.data:
                        self.after(0, lambda: self.panels["status"].update_health(response.data))
                except Exception:
                    pass
            
            self._stop_polling.wait(5)  # Poll every 5 seconds
    
    # =================================================================
    # CLEANUP
    # =================================================================
    
    def _on_close(self):
        """Handle window close"""
        self._stop_polling.set()
        
        if self.wake_engine:
            self.wake_engine.stop()
        
        if self.zmq_client:
            self.zmq_client.stop()
        
        if self.api_client:
            self.api_client.stop_health_monitor()
        
        self.destroy()


# =============================================================================
# ENTRY POINT
# =============================================================================

if __name__ == "__main__":
    app = ITHERISControlCenter()
    app.protocol("WM_DELETE_WINDOW", app._on_close)
    app.mainloop()
