#!/usr/bin/env python3
"""
Non-Blocking Async IPC Bridge - Python UI Reactor

This module implements the Python-side of the Split-Process Stream architecture.
It connects to the Rust Warden Daemon via ZMQ and provides async telemetry
without blocking the UI loop.
"""

import asyncio
import json
import zmq.asyncio
from dataclasses import dataclass
from typing import Optional, Callable, Any
from datetime import datetime


@dataclass
class DashboardTelemetry:
    cpu_usage: float
    memory_used_pct: float
    julia_status: str
    log_line: str


class ItherisUIBridge:
    """
    Non-blocking async bridge between Python UI and Rust Warden Daemon.
    
    Uses ZMQ SUB socket for telemetry (pub/sub pattern) and ZMQ PUB 
    socket for commands (fire-and-forget pattern).
    
    This isolation prevents UI freezes - the async receive loop runs
    independently of the rendering code.
    
    Port mapping:
    - Rust daemon PUB socket (telemetry) on 5555 -> Python SUB connects to 5555
    - Rust daemon REP socket (commands) on 5556 -> Python connects as REQ (not PUB)
    """
    
    def __init__(
        self,
        metrics_host: str = "127.0.0.1",
        metrics_port: int = 5555,
        command_host: str = "127.0.0.1", 
        command_port: int = 5556,
    ):
        self.metrics_host = metrics_host
        self.metrics_port = metrics_port
        self.command_host = command_host
        self.command_port = command_port
        
        self._context: Optional[zmq.asyncio.Context] = None
        self._subscriber: Optional[zmq.asyncio.Socket] = None
        self._commander: Optional[zmq.asyncio.Socket] = None
        
        self._last_packet: Optional[DashboardTelemetry] = None
        self._callback: Optional[Callable[[DashboardTelemetry], Any]] = None
        self._running = False
        self._poll_task: Optional[asyncio.Task] = None
        
    async def connect(self) -> bool:
        """Initialize ZMQ sockets and connect to Rust daemon."""
        try:
            self._context = zmq.asyncio.Context()
            
            # Subscriber for telemetry (non-blocking receive)
            self._subscriber = self._context.socket(zmq.SUB)
            self._subscriber.connect(f"tcp://{self.metrics_host}:{self.metrics_port}")
            self._subscriber.setsockopt_string(zmq.SUBSCRIBE, "")
            
            # REQ socket for commands (synchronous request/reply)
            self._commander = self._context.socket(zmq.REQ)
            self._commander.connect(f"tcp://{self.command_host}:{self.command_port}")
            self._commander.setsockopt(zmq.RCVTIMEO, 5000)
            
            return True
        except Exception as e:
            print(f"Bridge connection failed: {e}")
            return False
            
    async def disconnect(self) -> None:
        """Clean up ZMQ resources."""
        self._running = False
        if self._poll_task:
            self._poll_task.cancel()
            try:
                await self._poll_task
            except asyncio.CancelledError:
                pass
                
        if self._subscriber:
            self._subscriber.close()
        if self._commander:
            self._commander.close()
        if self._context:
            self._context.term()
            
    def _parse_packet(self, data: dict) -> Optional[DashboardTelemetry]:
        """Parse raw JSON into typed telemetry packet."""
        try:
            return DashboardTelemetry(
                cpu_usage=float(data.get("cpu_usage", 0.0)),
                memory_used_pct=float(data.get("memory_used_pct", 0.0)),
                julia_status=str(data.get("julia_status", "unknown")),
                log_line=str(data.get("log_line", "")),
            )
        except Exception as e:
            print(f"Packet parse error: {e}")
            return None
            
    async def receive_telemetry(self, ui_callback: Callable[[DashboardTelemetry], Any]) -> None:
        """
        Continuously receive telemetry without blocking.
        
        This is the core of the non-blocking architecture - the receive
        loop runs in a background task, allowing the UI to remain responsive.
        """
        self._callback = ui_callback
        self._running = True
        
        while self._running:
            try:
                message = await self._subscriber.recv_string()
                data = json.loads(message)
                packet = self._parse_packet(data)
                
                if packet and self._callback:
                    self._last_packet = packet
                    self._callback(packet)
                    
            except json.JSONDecodeError as e:
                print(f"JSON decode error: {e}")
            except asyncio.CancelledError:
                break
            except Exception as e:
                print(f"Telemetry receive error: {e}")
                await asyncio.sleep(1)
                
    def send_command(self, action: str, session_id: str = "ui") -> Optional[str]:
        """
        Send a command to the Rust Warden Daemon and get response.
        
        This sends a request via the REQ socket and waits for a response.
        Returns the response string or None on error.
        """
        if not self._commander:
            return None
            
        try:
            msg = json.dumps({
                "type": "chat_message",
                "session_id": session_id,
                "content": action,
            })
            self._commander.send_string(msg)
            response = self._commander.recv_string()
            return response
        except Exception as e:
            print(f"Command send error: {e}")
            return None
            
    def get_last_packet(self) -> Optional[DashboardTelemetry]:
        """Get the most recent telemetry packet received."""
        return self._last_packet


async def run_ui_demo():
    """
    Demo showing the non-blocking UI pattern.
    
    The telemetry receive loop runs independently, updating the
    packet store. The UI can query this store at its own pace.
    """
    bridge = ItherisUIBridge()
    
    if not await bridge.connect():
        print("Failed to connect to Rust daemon")
        return
        
    print("Connected to ITHERIS Warden Daemon")
    print("Receiving telemetry every ~200ms...\n")
    
    def on_telemetry(packet: DashboardTelemetry) -> None:
        """UI callback - called for each telemetry update."""
        print(f"CPU: {packet.cpu_usage:.1f}% | "
              f"Memory: {packet.memory_used_pct:.1f}% | "
              f"Julia: {packet.julia_status} | "
              f"{packet.log_line}")
              
    try:
        # Run receive loop in background
        receive_task = asyncio.create_task(bridge.receive_telemetry(on_telemetry))
        
        # Simulate UI rendering loop (runs at its own pace)
        for _ in range(20):
            await asyncio.sleep(0.5)
            packet = bridge.get_last_packet()
            if packet:
                # UI can render using the latest data without blocking
                pass
                
    except KeyboardInterrupt:
        print("\nShutting down...")
    finally:
        await bridge.disconnect()


if __name__ == "__main__":
    asyncio.run(run_ui_demo())