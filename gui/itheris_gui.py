#!/usr/bin/env python3
"""
ITHERIS SOVEREIGN - Desktop Shell (Chat Interface)

A Cyberpunk-styled desktop interface that connects to the ITHERIS daemon
via ZeroMQ IPC. Features real-time consciousness metrics, kernel decision
display, approval gates, and chat interface.

Requirements:
    pip install customtkinter pyzmq

Author: Itheris Architecture Team
Version: 2.0.0
"""

import customtkinter as ctk
import zmq
import json
import threading
import uuid
import queue
import numpy as np
import os
try:
    import sounddevice as sd
    SOUNDDEVICE_AVAILABLE = True
except ImportError:
    SOUNDDEVICE_AVAILABLE = False
    print("[GUI] sounddevice not available - voice wake word disabled")
from datetime import datetime
from dataclasses import dataclass, field
from typing import Optional

# Voice client integration
try:
    from voice_client import VoiceClient, VoiceConfig
    VOICE_CLIENT_AVAILABLE = True
except ImportError:
    VOICE_CLIENT_AVAILABLE = False
    print("[GUI] voice_client not available - voice features disabled")

ctk.set_appearance_mode("dark")
ctk.set_default_color_theme("blue")

CHAT_PORT = int(os.environ.get("ITHERIS_CHAT_PORT", "5555"))
METRICS_PORT = int(os.environ.get("ITHERIS_METRICS_PORT", "5556"))

COLORS = {
    "bg_primary": "#1a1a1a",
    "bg_secondary": "#242424",
    "bg_tertiary": "#2d2d2d",
    "border": "#3a3a3a",
    "text_primary": "#e8e8e8",
    "text_muted": "#888888",
    "accent_purple": "#7f77dd",
    "accent_teal": "#1d9e75",
    "accent_amber": "#ef9f27",
    "accent_coral": "#d85a30",
    "accent_red": "#e24b4a",
    "success": "#3b6d11",
    "warning": "#854f0b",
    "danger": "#a32d2d",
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


class WakeWordEngine:
    """
    Three-thread audio pipeline for non-blocking wake word detection.
    Uses openWakeWord for wake word detection and Moonshine for STT.
    
    Memory footprint:
      openWakeWord models: ~15MB
      Moonshine tiny:      ~26MB
      Total:               ~41MB
    """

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
            print("[WakeWord] sounddevice not available - wake word disabled")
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
        except ImportError as e:
            print(f"[WakeWord] openWakeWord not available: {e}")
            self._oww = None

        try:
            from moonshine_onnx import MoonshineOnnxModel
            self._moonshine = MoonshineOnnxModel(model_name="moonshine/tiny")
            print("[WakeWord] Moonshine tiny loaded (26MB)")
        except ImportError as e:
            print(f"[WakeWord] moonshine-onnx not available: {e}")
            self._moonshine = None
            
        self._models_loaded = True

    def start(self):
        # Lazy-load models when wake word feature is enabled
        if not self._models_loaded:
            self._load_models()
            
        if self._oww is None or self._moonshine is None:
            print("[WakeWord] Models not loaded — wake word disabled")
            return
 
        self._running = True
 
        threading.Thread(
            target=self._audio_capture_thread,
            daemon=True,
            name="itheris-audio-capture"
        ).start()
 
        threading.Thread(
            target=self._wake_word_thread,
            daemon=True,
            name="itheris-wake-word"
        ).start()
 
        threading.Thread(
            target=self._command_sender_thread,
            daemon=True,
            name="itheris-command-sender"
        ).start()
 
        print(f"[WakeWord] Listening for '{self.WAKE_WORD}' ...")

    def stop(self):
        self._running = False
        # Unload models when not in use to save memory
        self._oww = None
        self._moonshine = None
        self._models_loaded = False

    def _audio_capture_thread(self):
        if not SOUNDDEVICE_AVAILABLE:
            return
            
        def _callback(indata, frames, time_info, status):
            if status:
                pass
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
                    print("[WakeWord] Command audio captured, sending for transcription")
            else:
                rms = np.sqrt(np.mean(chunk ** 2))
                if rms < self.VAD_THRESHOLD:
                    continue

                prediction = self._oww.predict(chunk)
                score = max(prediction.values()) if prediction else 0.0

                if score >= self.WAKE_THRESHOLD:
                    print(f"[WakeWord] Wake word detected! Score={score:.3f}")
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
                transcript = self._moonshine.tokenizer.decode_batch(tokens)[0]
                transcript = transcript.strip()

                lower = transcript.lower()
                for variation in [self.WAKE_WORD, "itheris", "ethereal", "etheris"]:
                    if lower.startswith(variation):
                        transcript = transcript[len(variation):].strip()
                        break

                if transcript:
                    print(f"[WakeWord] Transcribed: '{transcript}'")
                    self.on_command(transcript)
                else:
                    print("[WakeWord] Empty transcript after wake word strip")

            except Exception as e:
                print(f"[WakeWord] Transcription error: {e}")


class ITHERISClient:
    def __init__(self, host="localhost"):
        self.ctx = zmq.Context()
        # Use REQ socket for request/response communication with daemon's REP socket
        self.dealer = self.ctx.socket(zmq.REQ)
        self.sub = self.ctx.socket(zmq.SUB)
        self.session = str(uuid.uuid4())[:8]

        self.dealer.connect(f"tcp://{host}:{CHAT_PORT}")
        self.sub.connect(f"tcp://{host}:{METRICS_PORT}")
        self.sub.setsockopt_string(zmq.SUBSCRIBE, "")

        self.on_response: Optional[callable] = None
        self.on_approval: Optional[callable] = None
        self.on_metrics: Optional[callable] = None
        self.on_error: Optional[callable] = None
        self._running = True

        threading.Thread(target=self._recv_loop, daemon=True).start()
        threading.Thread(target=self._metrics_loop, daemon=True).start()

    def send(self, content: str) -> str:
        msg_id = str(uuid.uuid4())[:12]
        payload = json.dumps({
            "type": "chat_message",
            "session_id": self.session,
            "message_id": msg_id,
            "content": content,
        })
        # PAIR socket sends single message without delimiter framing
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
                # PAIR socket - receive single frame directly (no delimiter frame)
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


class MetricBar(ctk.CTkFrame):
    def __init__(self, parent, label: str, **kwargs):
        super().__init__(parent, fg_color="transparent", **kwargs)
        self.label_w = ctk.CTkLabel(
            self, text=label, width=52, anchor="w", text_color=COLORS["text_muted"],
            font=("Courier New", 11)
        )
        self.label_w.pack(side="left")
        self.bar = ctk.CTkProgressBar(
            self, height=6, width=90, progress_color=COLORS["accent_teal"],
            fg_color=COLORS["bg_tertiary"]
        )
        self.bar.pack(side="left", padx=(4, 6))
        self.bar.set(0)
        self.val_w = ctk.CTkLabel(
            self, text="0.00", width=34, anchor="e", text_color=COLORS["text_primary"],
            font=("Courier New", 11, "bold")
        )
        self.val_w.pack(side="left")

    def update(self, value: float):
        self.bar.set(max(0.0, min(1.0, value)))
        self.val_w.configure(text=f"{value:.2f}")
        color = (
            COLORS["accent_coral"] if value < 0.45
            else COLORS["accent_amber"] if value < 0.65
            else COLORS["accent_teal"]
        )
        self.bar.configure(progress_color=color)


class MetricsSidebar(ctk.CTkFrame):
    def __init__(self, parent, **kwargs):
        super().__init__(
            parent, fg_color=COLORS["bg_secondary"], corner_radius=8, **kwargs
        )

        ctk.CTkLabel(
            self, text="ITHERIS", font=("Courier New", 14, "bold"),
            text_color=COLORS["accent_purple"]
        ).pack(pady=(14, 2))
        ctk.CTkLabel(
            self, text="sovereign intelligence", font=("Courier New", 10),
            text_color=COLORS["text_muted"]
        ).pack(pady=(0, 12))

        self.trust_frame = ctk.CTkFrame(
            self, fg_color=COLORS["bg_tertiary"], corner_radius=6
        )
        self.trust_frame.pack(fill="x", padx=12, pady=(0, 12))
        ctk.CTkLabel(
            self.trust_frame, text="Trust level", font=("Courier New", 10),
            text_color=COLORS["text_muted"]
        ).pack()
        self.trust_label = ctk.CTkLabel(
            self.trust_frame, text="TRUST_LIMITED", font=("Courier New", 11, "bold"),
            text_color=COLORS["accent_teal"]
        )
        self.trust_label.pack(pady=(0, 6))

        self.cycle_label = ctk.CTkLabel(
            self, text="Cycle 0", font=("Courier New", 10),
            text_color=COLORS["text_muted"]
        )
        self.cycle_label.pack(pady=(0, 8))

        sep = ctk.CTkFrame(self, height=1, fg_color=COLORS["border"])
        sep.pack(fill="x", padx=12, pady=6)

        ctk.CTkLabel(
            self, text="Consciousness metrics", font=("Courier New", 10),
            text_color=COLORS["text_muted"]
        ).pack(pady=(4, 8))

        self.bars = {}
        metrics = [("Φ", "phi"), ("MCAI", "mcai"), ("GWS", "gws"),
                    ("WMC", "wmc"), ("BCI", "bci"), ("TCS", "tcs")]
        for label, key in metrics:
            bar = MetricBar(self, label)
            bar.pack(fill="x", padx=12, pady=2)
            self.bars[key] = bar

        sep2 = ctk.CTkFrame(self, height=1, fg_color=COLORS["border"])
        sep2.pack(fill="x", padx=12, pady=10)

        self.alert_frame = ctk.CTkFrame(
            self, fg_color=COLORS["bg_tertiary"], corner_radius=6
        )
        self.alert_frame.pack(fill="x", padx=12)
        ctk.CTkLabel(
            self.alert_frame, text="Neural firewall", font=("Courier New", 10),
            text_color=COLORS["text_muted"]
        ).pack()
        self.alert_label = ctk.CTkLabel(
            self.alert_frame, text="NORMAL", font=("Courier New", 11, "bold"),
            text_color=COLORS["accent_teal"]
        )
        self.alert_label.pack(pady=(0, 6))

        self.conn_label = ctk.CTkLabel(
            self, text="●  offline", font=("Courier New", 10),
            text_color=COLORS["accent_red"]
        )
        self.conn_label.pack(pady=12, side="bottom")

    def update_metrics(self, m: dict):
        for key, bar in self.bars.items():
            bar.update(m.get(key, 0.0))

        trust = m.get("trust_level", "TRUST_LIMITED")
        self.trust_label.configure(text=trust)

        self.cycle_label.configure(text=f"Cycle {m.get('cycle_count', 0)}")

        alert = m.get("alert_level", "normal").upper()
        color = (
            COLORS["accent_red"] if alert == "CRITICAL"
            else COLORS["accent_amber"] if alert in ("WARNING", "WATCH")
            else COLORS["accent_teal"]
        )
        self.alert_label.configure(text=alert, text_color=color)

        self.conn_label.configure(text="●  online", text_color=COLORS["accent_teal"])


class ApprovalModal(ctk.CTkToplevel):
    def __init__(self, parent, data: dict, on_decision):
        super().__init__(parent)
        self.title("Kernel approval required")
        self.geometry("480x360")
        self.resizable(False, False)
        self.configure(fg_color=COLORS["bg_primary"])
        self.grab_set()

        risk = data.get("risk_score", 0.0)
        action = data.get("action", "unknown")
        desc = data.get("description", "")
        pid = data.get("proposal_id", "")
        caps = data.get("capabilities", [])

        risk_color = (
            COLORS["accent_red"] if risk > 0.05
            else COLORS["accent_amber"] if risk > 0.02
            else COLORS["accent_teal"]
        )

        ctk.CTkLabel(
            self, text="Action requires your approval",
            font=("Courier New", 13, "bold"), text_color=COLORS["text_primary"]
        ).pack(pady=(18, 4))
        ctk.CTkLabel(
            self, text=f"Proposal {pid[:12]}", font=("Courier New", 10),
            text_color=COLORS["text_muted"]
        ).pack()

        risk_frame = ctk.CTkFrame(
            self, fg_color=COLORS["bg_secondary"], corner_radius=8
        )
        risk_frame.pack(fill="x", padx=20, pady=12)
        ctk.CTkLabel(
            risk_frame, text=f"Risk score: {risk:.4f}",
            font=("Courier New", 12, "bold"), text_color=risk_color
        ).pack(pady=6)
        ctk.CTkLabel(
            risk_frame, text=f"Action: {action}", font=("Courier New", 11),
            text_color=COLORS["text_primary"]
        ).pack(pady=(0, 4))

        desc_frame = ctk.CTkFrame(
            self, fg_color=COLORS["bg_tertiary"], corner_radius=6
        )
        desc_frame.pack(fill="x", padx=20, pady=(0, 8))
        ctk.CTkLabel(
            desc_frame, text=desc, wraplength=420, justify="left",
            font=("Courier New", 10), text_color=COLORS["text_muted"]
        ).pack(padx=10, pady=8)

        if caps:
            ctk.CTkLabel(
                self, text="Capabilities: " + ", ".join(caps),
                font=("Courier New", 10), text_color=COLORS["text_muted"]
            ).pack()

        btn_frame = ctk.CTkFrame(self, fg_color="transparent")
        btn_frame.pack(pady=16)

        ctk.CTkButton(
            btn_frame, text="Deny", width=120, fg_color=COLORS["danger"],
            hover_color="#701515", font=("Courier New", 12, "bold"),
            command=lambda: self._decide(False, pid, on_decision)
        ).pack(side="left", padx=8)

        ctk.CTkButton(
            btn_frame, text="Approve", width=120, fg_color=COLORS["accent_teal"],
            hover_color="#0f6e56", font=("Courier New", 12, "bold"),
            command=lambda: self._decide(True, pid, on_decision)
        ).pack(side="left", padx=8)

    def _decide(self, approved: bool, proposal_id: str, callback):
        callback(proposal_id, approved)
        if hasattr(self.master, 'client') and self.master.client:
            self.master.client.ping()
        self.destroy()


class ChatPane(ctk.CTkFrame):
    def __init__(self, parent, **kwargs):
        super().__init__(parent, fg_color=COLORS["bg_primary"], corner_radius=0, **kwargs)

        self.history = ctk.CTkScrollableFrame(
            self, fg_color=COLORS["bg_primary"],
            scrollbar_button_color=COLORS["bg_tertiary"]
        )
        self.history.pack(fill="both", expand=True, padx=0, pady=0)

        input_frame = ctk.CTkFrame(self, fg_color=COLORS["bg_secondary"], corner_radius=0)
        input_frame.pack(fill="x", side="bottom")

        self.input = ctk.CTkEntry(
            input_frame, placeholder_text="Talk to ITHERIS...",
            font=("Courier New", 13), fg_color=COLORS["bg_tertiary"],
            border_color=COLORS["border"], text_color=COLORS["text_primary"], height=44
        )
        self.input.pack(side="left", fill="x", expand=True, padx=(12, 6), pady=10)
        self.input.bind("<Return>", self._on_enter)

        # Voice button
        self.voice_btn = ctk.CTkButton(
            input_frame, text="🎤", width=44, height=44,
            font=("Courier New", 16), fg_color=COLORS["bg_tertiary"],
            hover_color=COLORS["accent_teal"], command=self._on_voice_click
        )
        self.voice_btn.pack(side="right", padx=(0, 6), pady=10)
        
        self.send_btn = ctk.CTkButton(
            input_frame, text="Send", width=80, font=("Courier New", 12, "bold"),
            fg_color=COLORS["accent_purple"], hover_color="#534ab7", command=self._on_send
        )
        self.send_btn.pack(side="right", padx=(0, 12), pady=10)
        
        # Voice tooltip
        self.voice_tooltip = "Click to toggle voice mode\nSay 'Itheris' to activate voice"

        self.on_send = None

    def _on_enter(self, event):
        self._on_send()

    def _on_send(self):
        text = self.input.get().strip()
        if not text or self.on_send is None:
            return
        self.input.delete(0, "end")
        self.on_send(text)
        if hasattr(self.master, 'client') and self.master.client:
            self.master.client.ping()
    
    def _on_voice_click(self):
        """Handle voice button click"""
        if hasattr(self.master, '_toggle_voice'):
            self.master._toggle_voice()

    def add_message(self, entry: ChatEntry):
        bubble = self._make_bubble(entry)
        bubble.pack(fill="x", padx=12, pady=4, anchor="w")
        self.history.after(50, lambda: self.history._parent_canvas.yview_moveto(1))

    def _make_bubble(self, entry: ChatEntry) -> ctk.CTkFrame:
        is_user = entry.role == "user"
        is_kernel = entry.role == "kernel"
        is_system = entry.role == "system"

        outer = ctk.CTkFrame(self.history, fg_color="transparent")

        if is_user:
            fg = COLORS["accent_purple"]
            pad = (120, 0)
            label_text = "You"
            label_color = COLORS["accent_purple"]
        elif is_kernel:
            fg = COLORS["bg_tertiary"]
            pad = (0, 120)
            label_text = "Kernel"
            label_color = COLORS["accent_amber"]
        elif is_system:
            fg = COLORS["bg_secondary"]
            pad = (0, 0)
            label_text = "System"
            label_color = COLORS["text_muted"]
        else:
            fg = COLORS["bg_secondary"]
            pad = (0, 80)
            label_text = "ITHERIS"
            label_color = COLORS["accent_teal"]

        meta_row = ctk.CTkFrame(outer, fg_color="transparent")
        meta_row.pack(fill="x", padx=(pad[0], pad[1]))
        ctk.CTkLabel(
            meta_row, text=label_text, font=("Courier New", 10, "bold"),
            text_color=label_color
        ).pack(side="left")
        ctk.CTkLabel(
            meta_row, text=entry.timestamp, font=("Courier New", 9),
            text_color=COLORS["text_muted"]
        ).pack(side="right")

        bubble_frame = ctk.CTkFrame(outer, fg_color=fg, corner_radius=8)
        bubble_frame.pack(fill="x", padx=(pad[0], pad[1]), pady=(2, 0))

        ctk.CTkLabel(
            bubble_frame, text=entry.content, wraplength=480, justify="left",
            font=("Courier New", 12), text_color=COLORS["text_primary"], anchor="w"
        ).pack(padx=12, pady=8, anchor="w")

        meta = entry.metadata
        if meta.get("kernel_decision"):
            kd = meta["kernel_decision"]
            risk = meta.get("risk_score", 0.0)
            kd_color = COLORS["accent_teal"] if kd == "APPROVED" else COLORS["accent_red"]
            footer = ctk.CTkFrame(outer, fg_color="transparent")
            footer.pack(fill="x", padx=(pad[0], pad[1]))
            ctk.CTkLabel(
                footer,
                text=f"Kernel: {kd}  ·  risk {risk:.4f}  ·  {meta.get('trust_level','')}",
                font=("Courier New", 9), text_color=kd_color
            ).pack(side="left", pady=2)

        return outer

    def set_thinking(self, thinking: bool):
        if thinking:
            self.send_btn.configure(text="...", state="disabled", fg_color=COLORS["bg_tertiary"])
        else:
            self.send_btn.configure(text="Send", state="normal", fg_color=COLORS["accent_purple"])


class StatusBar(ctk.CTkFrame):
    def __init__(self, parent, **kwargs):
        super().__init__(
            parent, fg_color=COLORS["bg_tertiary"], corner_radius=0, height=28, **kwargs
        )
        self.pack_propagate(False)
        self.label = ctk.CTkLabel(
            self, text="Connecting to ITHERIS...", font=("Courier New", 10),
            text_color=COLORS["text_muted"]
        )
        self.label.pack(side="left", padx=12)
        self.right = ctk.CTkLabel(
            self, text="", font=("Courier New", 10), text_color=COLORS["text_muted"]
        )
        self.right.pack(side="right", padx=12)

    def set(self, text: str, right: str = ""):
        self.label.configure(text=text)
        self.right.configure(text=right)


class ITHERISApp(ctk.CTk):
    def __init__(self):
        super().__init__()
        self.title("ITHERIS — Sovereign Intelligence")
        self.geometry("1100x720")
        self.configure(fg_color=COLORS["bg_primary"])
        self.protocol("WM_DELETE_WINDOW", self._on_close)

        self.client: Optional[ITHERISClient] = None
        self.pending_msg_id: Optional[str] = None
        self.wake_engine: Optional[WakeWordEngine] = None
        self.voice_client: Optional[VoiceClient] = None
        self.voice_enabled: bool = True

        self._build_ui()
        self._connect()
        self._init_voice()

    def _build_ui(self):
        top = ctk.CTkFrame(
            self, fg_color=COLORS["bg_secondary"], corner_radius=0, height=48
        )
        top.pack(fill="x", side="top")
        top.pack_propagate(False)
        ctk.CTkLabel(
            top, text="ITHERIS", font=("Courier New", 16, "bold"),
            text_color=COLORS["accent_purple"]
        ).pack(side="left", padx=16)
        ctk.CTkLabel(
            top,
            text="Integrated Temporal Hierarchical Entity for Reasoning and Intelligence System",
            font=("Courier New", 9), text_color=COLORS["text_muted"]
        ).pack(side="left")

        self.status = StatusBar(self)
        self.status.pack(fill="x", side="bottom")

        body = ctk.CTkFrame(self, fg_color="transparent")
        body.pack(fill="both", expand=True)

        self.sidebar = MetricsSidebar(body, width=200)
        self.sidebar.pack(side="right", fill="y", padx=(0, 0), pady=0)

        div = ctk.CTkFrame(body, width=1, fg_color=COLORS["border"])
        div.pack(side="right", fill="y")

        self.chat = ChatPane(body)
        self.chat.pack(side="left", fill="both", expand=True)
        self.chat.on_send = self._on_user_send

    def _connect(self):
        try:
            self.client = ITHERISClient()
            self.client.on_response = self._on_response
            self.client.on_approval = self._on_approval_request
            self.client.on_metrics = self._on_metrics
            self.client.on_error = self._on_error

            self._add_system_message(
                "Connected to ITHERIS. The cognitive cycle is running.\n"
                "Type a message to begin."
            )
            self.status.set("Connected", f"Session {self.client.session}")

        except Exception as e:
            self._add_system_message(
                f"Could not connect to ITHERIS: {e}\n"
                "Make sure the Julia kernel is running with ZMQBridge started."
            )
            self.status.set("Offline — start the Julia kernel to connect")

    def _init_voice(self):
        """Initialize voice client for STT/TTS"""
        if not VOICE_CLIENT_AVAILABLE:
            self.status.set("Voice not available - install voice_client.py", "")
            return
        
        def on_transcript(text: str):
            """Handle voice transcription"""
            self.after(0, lambda: self._on_user_send(text))
        
        def on_listening(listening: bool):
            """Update UI when listening state changes"""
            if listening:
                self.status.set("🎤 Listening...", f"Session {self.client.session}")
            else:
                self.status.set("Ready", f"Session {self.client.session}")
        
        def on_speaking(speaking: bool):
            """Update UI when speaking state changes"""
            if speaking:
                self.status.set("🔊 Speaking...", f"Session {self.client.session}")
            else:
                self.status.set("Ready", f"Session {self.client.session}")
        
        self.voice_client = VoiceClient(
            on_transcript=on_transcript,
            on_listening=on_listening,
            on_speaking=on_speaking
        )
        
        if self.voice_client.start():
            self.status.set("Ready — say 'Itheris' to activate voice", "")
        else:
            self.status.set("Voice disabled - check configuration", "")

    def _on_user_send(self, text: str):
        ts = datetime.now().strftime("%H:%M:%S")
        self.chat.add_message(ChatEntry("user", text, ts))
        self.chat.set_thinking(True)
        self.status.set("ITHERIS is processing...")

        if self.client:
            self.pending_msg_id = self.client.send(text)
        else:
            self.after(500, lambda: self._add_system_message("Not connected."))
            self.chat.set_thinking(False)

    def _on_response(self, data: dict):
        self.after(0, lambda: self._handle_response(data))

    def _handle_response(self, data: dict):
        ts = datetime.now().strftime("%H:%M:%S")
        content = data.get("content", "")
        self.chat.add_message(ChatEntry(
            role="itheris",
            content=content,
            timestamp=ts,
            metadata={
                "kernel_decision": data.get("kernel_decision", ""),
                "trust_level": data.get("trust_level", ""),
                "risk_score": data.get("risk_score", 0.0),
            }
        ))
        self.chat.set_thinking(False)
        self.status.set("Ready", f"Session {self.client.session}")
        
        # Speak response if voice is enabled
        if content and len(content) < 500:  # Only speak short responses
            self._speak_response(content)

    def _on_approval_request(self, data: dict):
        self.after(0, lambda: self._show_approval(data))

    def _show_approval(self, data: dict):
        def on_decision(proposal_id: str, approved: bool):
            if self.client:
                self.client.approve(proposal_id, approved)
            ts = datetime.now().strftime("%H:%M:%S")
            decision_text = "Approved" if approved else "Denied"
            self.chat.add_message(ChatEntry(
                role="kernel",
                content=f"You {decision_text.lower()} proposal {proposal_id[:10]}",
                timestamp=ts,
            ))

        ApprovalModal(self, data, on_decision)

    def _on_metrics(self, data: dict):
        self.after(0, lambda: self.sidebar.update_metrics(data))

    def _on_error(self, data: dict):
        self.after(0, lambda: self._add_system_message(f"Error: {data.get('error', 'unknown')}"))
        self.after(0, lambda: self.chat.set_thinking(False))

    def _add_system_message(self, text: str):
        ts = datetime.now().strftime("%H:%M:%S")
        self.chat.add_message(ChatEntry("system", text, ts))

    def _toggle_voice(self):
        """Toggle voice input/output"""
        if not self.voice_client:
            return
        
        self.voice_enabled = not self.voice_enabled
        
        if self.voice_enabled:
            self.voice_client.start()
            self._add_system_message("🔊 Voice enabled")
        else:
            self.voice_client.stop()
            self._add_system_message("🔇 Voice disabled")
    
    def _speak_response(self, text: str):
        """Speak response using TTS"""
        if self.voice_client and self.voice_enabled and not self.voice_client.is_speaking:
            threading.Thread(
                target=self.voice_client.speak,
                args=(text,),
                daemon=True
            ).start()
    
    def _on_close(self):
        if self.wake_engine:
            self.wake_engine.stop()
        if self.voice_client:
            self.voice_client.stop()
        if self.client:
            self.client.stop()
        self.destroy()


if __name__ == "__main__":
    app = ITHERISApp()
    app.mainloop()