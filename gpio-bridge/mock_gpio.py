#!/usr/bin/env python3
"""
Mock GPIO module for testing on non-Raspberry Pi systems
Simulates GPIO behavior for development and testing
Matches RPi.GPIO API
"""

import time
import random
import threading
from enum import IntEnum

# Pin modes
IN = 0
OUT = 1

# Pin states
LOW = 0
HIGH = 1

# Pull up/down
PUD_OFF = 0
PUD_DOWN = 1
PUD_UP = 2

# Edge detection
RISING = 0
FALLING = 1
BOTH = 2

# Board numbering
BOARD = 0
BCM = 1

# Simulated pin states
_pin_states = {}
_pin_modes = {}
_callbacks = {}

def setmode(mode):
    pass

def setup(pin, mode, pull_up_down=PUD_OFF):
    _pin_modes[pin] = mode
    _pin_states[pin] = LOW if pull_up_down == PUD_DOWN else HIGH

def input(pin):
    # Simulate heartbeat signal for testing
    if pin == 6:  # Heartbeat pin
        # Simulate 100Hz heartbeat with occasional misses
        t = time.time()
        if int(t * 100) % 100 < 97:  # 97% success rate (simulate occasional misses)
            return HIGH
        else:
            return LOW
    return _pin_states.get(pin, LOW)

def output(pin, value):
    _pin_states[pin] = value

def cleanup():
    _pin_states.clear()
    _pin_modes.clear()
    _callbacks.clear()

def add_event_detect(pin, edge, callback=None, bouncemax=None):
    _callbacks[pin] = callback
    # Simulate periodic callback for testing
    def simulate_events():
        while True:
            time.sleep(0.01)  # 10ms
            if pin in _callbacks and _callbacks[pin]:
                try:
                    _callbacks[pin](pin)
                except:
                    pass
    threading.Thread(target=simulate_events, daemon=True).start()

def remove_event_detect(pin):
    if pin in _callbacks:
        del _callbacks[pin]

def wait_for_edge(pin, edge, timeout=None):
    time.sleep(0.01)
    return pin

def event_detected(pin):
    return False