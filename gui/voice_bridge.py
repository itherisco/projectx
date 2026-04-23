#!/usr/bin/env python3
"""
voice_bridge.py - Wake word detection bridge for ITHERIS

Uses openWakeWord to detect "hey itheris" wake word and publishes
notifications via ZMQ to the Julia kernel.

Dependencies:
    pip install openwakeword sounddevice numpy pyzmq

Usage:
    python3 voice_bridge.py
"""

import sys
import time
import logging
import numpy as np
import zmq
import sounddevice as sd

# Configure logging
logging.basicConfig(
    level=logging.INFO,
    format='%(asctime)s - %(name)s - %(levelname)s - %(message)s'
)
logger = logging.getLogger('VoiceBridge')

# Audio configuration
SAMPLE_RATE = 16000
CHUNK_SIZE = 1280  # 80ms at 16kHz (required by openWakeWord)
CHANNELS = 1
WAKE_WORD_THRESHOLD = 0.5
ZMQ_PUB_ADDRESS = "tcp://127.0.0.1:5557"

class VoiceBridge:
    """
    Voice bridge that detects wake words and notifies ITHERIS via ZMQ.
    """
    
    def __init__(self, wake_word_model="hey_itheris", threshold=0.5):
        self.wake_word = wake_word_model
        self.threshold = threshold
        self.context = None
        self.socket = None
        self.oww = None
        self._running = False
        
    def initialize(self):
        """Initialize openWakeWord and ZMQ socket."""
        try:
            import openwakeword
            
            # Load the wake word model
            # Note: In production, you'd need the actual model file
            # For now, we'll use the base model or create a simple threshold-based detector
            logger.info(f"Initializing openWakeWord with model: {self.wake_word}")
            
            try:
                self.oww = openwakeword.Model(self.wake_word)
                logger.info("openWakeWord model loaded successfully")
            except Exception as e:
                logger.warning(f"Could not load openWakeWord model, using fallback: {e}")
                self.oww = None
            
            # Initialize ZMQ publisher
            self.context = zmq.Context()
            self.socket = self.context.socket(zmq.PUB)
            self.socket.bind(ZMQ_PUB_ADDRESS)
            logger.info(f"ZMQ publisher bound to {ZMQ_PUB_ADDRESS}")
            
            return True
            
        except ImportError as e:
            logger.error(f"Required dependency not installed: {e}")
            logger.error("Run: pip install openwakeword sounddevice numpy pyzmq")
            return False
        except Exception as e:
            logger.error(f"Failed to initialize voice bridge: {e}")
            return False
    
    def audio_callback(self, indata, frames, time_info, status):
        """Process audio chunk and detect wake word."""
        if status:
            logger.warning(f"Audio status: {status}")
        
        try:
            # Convert to float32 and flatten
            audio = indata[:, 0].astype(np.float32)
            
            if self.oww is not None:
                # Use openWakeWord for detection
                prediction = self.oww.predict(audio)
                
                if prediction > self.threshold:
                    self._handle_wake_word(prediction, audio)
            else:
                # Fallback: simple energy-based detection for testing
                rms = np.sqrt(np.mean(audio ** 2))
                if rms > 0.1:  # Simple threshold
                    logger.debug(f"Audio energy: {rms:.4f}")
                    if rms > 0.3:  # Likely speech/sound
                        self._handle_wake_word(rms, audio, fallback=True)
                    
        except Exception as e:
            logger.error(f"Error in audio callback: {e}")
    
    def _handle_wake_word(self, confidence, audio, fallback=False):
        """Handle wake word detection and send ZMQ message."""
        timestamp = time.time()
        
        message = {
            "type": "wake_word",
            "confidence": float(confidence),
            "timestamp": timestamp,
            "wake_word": self.wake_word,
            "fallback": fallback
        }
        
        try:
            self.socket.send_json(message)
            if fallback:
                logger.info(f"Audio event detected (fallback): {confidence:.2f}")
            else:
                logger.info(f"Wake word detected: {confidence:.2f}")
        except Exception as e:
            logger.error(f"Failed to send ZMQ message: {e}")
    
    def start(self):
        """Start the voice bridge."""
        if not self.initialize():
            logger.error("Failed to initialize, exiting")
            return False
        
        self._running = True
        logger.info("Voice bridge starting...")
        logger.info("Listening for wake word: 'hey itheris'")
        logger.info("Press Ctrl+C to stop")
        
        try:
            with sd.InputStream(
                samplerate=SAMPLE_RATE,
                blocksize=CHUNK_SIZE,
                channels=CHANNELS,
                dtype=np.float32,
                callback=self.audio_callback
            ):
                logger.info("Audio stream opened successfully")
                
                # Keep running until interrupted
                while self._running:
                    time.sleep(1)
                    
        except KeyboardInterrupt:
            logger.info("Keyboard interrupt received")
        except Exception as e:
            logger.error(f"Error in audio stream: {e}")
        finally:
            self.stop()
        
        return True
    
    def stop(self):
        """Stop the voice bridge and cleanup."""
        logger.info("Stopping voice bridge...")
        self._running = False
        
        if self.socket:
            try:
                self.socket.close()
                logger.info("ZMQ socket closed")
            except:
                pass
        
        if self.context:
            try:
                self.context.term()
                logger.info("ZMQ context terminated")
            except:
                pass
        
        logger.info("Voice bridge stopped")


def main():
    """Main entry point."""
    import argparse
    
    parser = argparse.ArgumentParser(description="ITHERIS Voice Bridge")
    parser.add_argument(
        "--model", 
        default="hey_itheris",
        help="Wake word model name (default: hey_itheris)"
    )
    parser.add_argument(
        "--threshold", 
        type=float, 
        default=0.5,
        help="Detection threshold (default: 0.5)"
    )
    parser.add_argument(
        "--verbose", 
        action="store_true",
        help="Enable verbose logging"
    )
    
    args = parser.parse_args()
    
    if args.verbose:
        logging.getLogger().setLevel(logging.DEBUG)
    
    bridge = VoiceBridge(
        wake_word_model=args.model,
        threshold=args.threshold
    )
    
    success = bridge.start()
    sys.exit(0 if success else 1)


if __name__ == "__main__":
    main()
