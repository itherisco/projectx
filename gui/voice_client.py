#!/usr/bin/env python3
"""
Voice Client for ITHERIS GUI

Provides voice interaction capabilities:
- Wake word detection using openWakeWord
- Speech-to-Text via Whisper
- Text-to-Speech playback
- Integration with ItherisClient for ZMQ communication

Requirements:
    pip install openwakeword moonshine-onnx sounddevice numpy requests

Author: Itheris Architecture Team
Version: 1.0.0
"""

import numpy as np
import threading
import queue
import tempfile
import requests
import os
from typing import Optional, Callable
from dataclasses import dataclass

# Audio recording
try:
    import sounddevice as sd
    SOUNDDEVICE_AVAILABLE = True
except ImportError:
    SOUNDDEVICE_AVAILABLE = False
    print("[Voice] sounddevice not available - voice disabled")

# Wake word detection
try:
    from openwakeword.model import Model as OWWModel
    OWW_AVAILABLE = True
except ImportError:
    OWW_AVAILABLE = False
    print("[Voice] openwakeword not available - wake word disabled")

# STT (Moonshine)
try:
    from moonshine_onnx import MoonshineOnnxModel
    MOONSHINE_AVAILABLE = True
except ImportError:
    MOONSHINE_AVAILABLE = False
    print("[Voice] moonshine-onnx not available - local STT disabled")


@dataclass
class VoiceConfig:
    """Voice service configuration"""
    enabled: bool = True
    stt_provider: str = "groq"  # "groq", "openai", "moonshine"
    tts_provider: str = "groq"  # "groq", "openai"
    api_key: Optional[str] = None
    tts_voice: str = "nova"  # alloy, echo, fable, onyx, nova, shimmer
    tts_model: str = "tts-1"
    stt_model: str = "whisper-1"
    wake_word: str = "itheris"
    sample_rate: int = 16000
    silence_threshold: float = 0.02
    silence_timeout_secs: float = 2.0
    max_record_secs: int = 30
    
    @classmethod
    def from_env(cls) -> "VoiceConfig":
        """Load configuration from environment variables"""
        return cls(
            enabled=os.environ.get("ITHERIS_VOICE_ENABLED", "true").lower() == "true",
            stt_provider=os.environ.get("ITHERIS_STT_PROVIDER", "groq"),
            tts_provider=os.environ.get("ITHERIS_TTS_PROVIDER", "groq"),
            api_key=os.environ.get("GROQ_API_KEY") or os.environ.get("OPENAI_API_KEY"),
            tts_voice=os.environ.get("ITHERIS_TTS_VOICE", "nova"),
            tts_model=os.environ.get("ITHERIS_TTS_MODEL", "tts-1"),
            stt_model=os.environ.get("ITHERIS_STT_MODEL", "whisper-1"),
            wake_word=os.environ.get("ITHERIS_WAKE_WORD", "itheris"),
        )


class VoiceClient:
    """
    Voice client for ITHERIS GUI.
    
    Handles wake word detection, speech-to-text, and text-to-speech.
    """
    
    # Audio configuration
    SAMPLE_RATE = 16000
    CHUNK_SIZE = 1600  # 100ms chunks at 16kHz
    
    def __init__(
        self,
        config: Optional[VoiceConfig] = None,
        on_transcript: Optional[Callable[[str], None]] = None,
        on_listening: Optional[Callable[[bool], None]] = None,
        on_speaking: Optional[Callable[[bool], None]] = None
    ):
        self.config = config or VoiceConfig.from_env()
        self.on_transcript = on_transcript
        self.on_listening = on_listening
        self.on_speaking = on_speaking
        
        # State
        self.is_running = False
        self.is_listening = False
        self.is_speaking = False
        
        # Audio queue
        self.audio_queue = queue.Queue(maxsize=100)
        
        # Models (lazy loaded)
        self._wake_model: Optional[OWWModel] = None
        self._stt_model: Optional[MoonshineOnnxModel] = None
        self._models_loaded = False
        
        # Threads
        self._threads: list[threading.Thread] = []
        
        # Check availability
        if not SOUNDDEVICE_AVAILABLE:
            self.config.enabled = False
            print("[Voice] Disabled - sounddevice not available")
        elif not self.config.api_key and self.config.stt_provider in ["groq", "openai"]:
            print("[Voice] Warning - API key not set for cloud STT")
    
    def _load_models(self) -> bool:
        """Lazy load wake word and STT models"""
        if self._models_loaded:
            return True
        
        if not self.config.enabled:
            return False
        
        print("[Voice] Loading models...")
        
        # Load wake word model
        if OWW_AVAILABLE:
            try:
                # Use "hey_jarvis" model as it's close to "itheris"
                self._wake_model = OWWModel(
                    wakeword_models=["hey_jarvis"],
                    inference_framework="onnx"
                )
                print("[Voice] Wake word model loaded")
            except Exception as e:
                print(f"[Voice] Failed to load wake word model: {e}")
                self._wake_model = None
        
        # Load STT model (Moonshine for local)
        if MOONSHINE_AVAILABLE and self.config.stt_provider == "moonshine":
            try:
                self._stt_model = MoonshineOnnxModel(model_name="moonshine/tiny")
                print("[Voice] Moonshine STT model loaded")
            except Exception as e:
                print(f"[Voice] Failed to load Moonshine: {e}")
                self._stt_model = None
        
        self._models_loaded = True
        return True
    
    def start(self) -> bool:
        """Start voice service"""
        if not self.config.enabled:
            print("[Voice] Cannot start - disabled")
            return False
        
        if self.is_running:
            return True
        
        # Load models
        if not self._load_models():
            print("[Voice] Failed to load models")
            return False
        
        self.is_running = True
        
        # Start audio capture thread
        if SOUNDDEVICE_AVAILABLE:
            t = threading.Thread(target=self._audio_capture_loop, daemon=True)
            t.start()
            self._threads.append(t)
        
        # Start wake word detection thread
        if self._wake_model is not None:
            t = threading.Thread(target=self._wake_word_loop, daemon=True)
            t.start()
            self._threads.append(t)
            print(f"[Voice] Listening for wake word: \"{self.config.wake_word}\"")
        
        return True
    
    def stop(self):
        """Stop voice service"""
        self.is_running = False
        self.is_listening = False
        self._threads.clear()
        print("[Voice] Stopped")
    
    def _audio_capture_loop(self):
        """Continuously capture audio from microphone"""
        def callback(indata, frames, time_info, status):
            if status:
                pass
            if self.is_running and not self.is_speaking:
                try:
                    self.audio_queue.put_nowait(indata[:, 0].copy())
                except queue.Full:
                    pass
        
        try:
            with sd.InputStream(
                samplerate=self.SAMPLE_RATE,
                channels=1,
                dtype='float32',
                blocksize=self.CHUNK_SIZE,
                callback=callback
            ):
                print("[Voice] Audio capture started")
                while self.is_running:
                    sd.sleep(100)
        except Exception as e:
            print(f"[Voice] Audio capture error: {e}")
            self.is_running = False
    
    def _wake_word_loop(self):
        """Detect wake word and trigger recording"""
        if self._wake_model is None:
            return
        
        recording = False
        record_buffer = []
        silence_frames = 0
        max_silence_frames = int(self.config.silence_timeout_secs * 10)  # 100ms chunks
        
        while self.is_running:
            try:
                chunk = self.audio_queue.get(timeout=0.5)
            except queue.Empty:
                continue
            
            if recording:
                record_buffer.append(chunk)
                
                # Check for silence (VAD)
                rms = np.sqrt(np.mean(chunk ** 2))
                if rms < self.config.silence_threshold:
                    silence_frames += 1
                    if silence_frames >= max_silence_frames:
                        # Stop recording
                        recording = False
                        audio_data = np.concatenate(record_buffer)
                        record_buffer = []
                        silence_frames = 0
                        self._process_utterance(audio_data)
                else:
                    silence_frames = 0
            else:
                # Check for wake word
                rms = np.sqrt(np.mean(chunk ** 2))
                if rms < self.config.silence_threshold:
                    continue
                
                prediction = self._wake_model.predict(chunk)
                score = max(prediction.values()) if prediction else 0.0
                
                if score >= 0.5:  # Wake threshold
                    print(f"[Voice] Wake word detected! (score: {score:.2f})")
                    recording = True
                    record_buffer = [chunk]
                    silence_frames = 0
                    self._set_listening(True)
                    self._wake_model.reset()
    
    def _process_utterance(self, audio_data: np.ndarray):
        """Process recorded audio through STT"""
        self._set_listening(False)
        print("[Voice] Processing speech...")
        
        try:
            transcript = self._transcribe(audio_data)
            if transcript:
                # Strip wake word
                transcript = self._strip_wake_word(transcript)
                if transcript:
                    print(f"[Voice] Transcribed: \"{transcript}\"")
                    if self.on_transcript:
                        self.on_transcript(transcript)
        except Exception as e:
            print(f"[Voice] Transcription error: {e}")
    
    def _transcribe(self, audio_data: np.ndarray) -> str:
        """Transcribe audio using configured STT provider"""
        if self.config.stt_provider == "moonshine" and self._stt_model is not None:
            # Local Moonshine STT
            tokens = self._stt_model.generate(audio_data[np.newaxis])
            transcript = self._stt_model.tokenizer.decode_batch(tokens)[0]
            return transcript.strip()
        
        # Cloud STT (Groq/OpenAI)
        return self._transcribe_cloud(audio_data)
    
    def _transcribe_cloud(self, audio_data: np.ndarray) -> str:
        """Transcribe using cloud API"""
        if not self.config.api_key:
            raise ValueError("API key not configured")
        
        # Save audio to temp WAV file
        import wave
        import io
        
        wav_buffer = io.BytesIO()
        with wave.open(wav_buffer, 'wb') as wav:
            wav.setnchannels(1)
            wav.setsampwidth(2)  # 16-bit
            wav.setframerate(self.SAMPLE_RATE)
            # Convert float32 to int16
            audio_int = (audio_data * 32767).astype(np.int16)
            wav.writeframes(audio_int.tobytes())
        
        wav_buffer.seek(0)
        
        # API endpoint
        if self.config.stt_provider == "openai":
            url = "https://api.openai.com/v1/audio/transcriptions"
        else:
            url = "https://api.groq.com/openai/v1/audio/transcriptions"
        
        # Send request
        files = {'file': ('audio.wav', wav_buffer, 'audio/wav')}
        data = {'model': self.config.stt_model}
        headers = {'Authorization': f'Bearer {self.config.api_key}'}
        
        response = requests.post(url, headers=headers, files=files, data=data, timeout=30)
        response.raise_for_status()
        
        result = response.json()
        return result.get('text', '').strip()
    
    def speak(self, text: str) -> bool:
        """Synthesize speech from text"""
        if not text or not self.config.api_key:
            return False
        
        self._set_speaking(True)
        
        try:
            # API endpoint
            if self.config.tts_provider == "openai":
                url = "https://api.openai.com/v1/audio/speech"
            else:
                url = "https://api.groq.com/openai/v1/audio/speech"
            
            headers = {
                'Authorization': f'Bearer {self.config.api_key}',
                'Content-Type': 'application/json'
            }
            data = {
                'model': self.config.tts_model,
                'input': text,
                'voice': self.config.tts_voice
            }
            
            response = requests.post(url, headers=headers, json=data, timeout=30)
            response.raise_for_status()
            
            # Play audio
            audio_data = response.content
            self._play_audio(audio_data)
            
            return True
            
        except Exception as e:
            print(f"[Voice] TTS error: {e}")
            return False
        finally:
            self._set_speaking(False)
    
    def _play_audio(self, audio_data: bytes):
        """Play audio data through speakers"""
        try:
            import subprocess
            import tempfile
            
            # Save to temp file and play with mpg123 or aplay
            with tempfile.NamedTemporaryFile(suffix='.mp3', delete=False) as f:
                f.write(audio_data)
                temp_path = f.name
            
            # Try different players
            for player in ['mpg123', 'ffplay -autoexit -nodisp', 'aplay']:
                try:
                    cmd = player.split() + [temp_path]
                    subprocess.run(cmd, capture_output=True, timeout=60)
                    break
                except:
                    continue
            
            os.unlink(temp_path)
            
        except Exception as e:
            print(f"[Voice] Audio playback error: {e}")
    
    def _strip_wake_word(self, transcript: str) -> str:
        """Remove wake word from transcript"""
        wake_words = [
            self.config.wake_word.lower(),
            "hey itheris",
            "ok itheris",
            "hello itheris",
        ]
        
        lower = transcript.lower()
        for ww in wake_words:
            if lower.startswith(ww):
                return transcript[len(ww):].strip().lstrip(',').strip()
        
        return transcript.strip()
    
    def _set_listening(self, listening: bool):
        """Update listening state"""
        self.is_listening = listening
        if self.on_listening:
            self.on_listening(listening)
    
    def _set_speaking(self, speaking: bool):
        """Update speaking state"""
        self.is_speaking = speaking
        if self.on_speaking:
            self.on_speaking(speaking)
    
    @property
    def is_available(self) -> bool:
        """Check if voice service is available"""
        return self.config.enabled and SOUNDDEVICE_AVAILABLE


# Test function
if __name__ == "__main__":
    def on_transcript(text):
        print(f"Transcribed: {text}")
    
    def on_listening(listening):
        status = "LISTENING" if listening else "NOT LISTENING"
        print(f"[Status] {status}")
    
    voice = VoiceClient(
        on_transcript=on_transcript,
        on_listening=on_listening
    )
    
    if voice.start():
        print("Voice service started. Press Ctrl+C to stop.")
        try:
            while True:
                import time
                time.sleep(1)
        except KeyboardInterrupt:
            voice.stop()
            print("\nStopped.")
    else:
        print("Failed to start voice service.")
