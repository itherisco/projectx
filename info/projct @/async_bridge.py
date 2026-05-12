"""
Async bridge for non-blocking Julia communication
Improves responsiveness by running simulation in background
"""

import asyncio
import subprocess
import json
import queue
import threading
import time
from typing import Dict, Any, Optional, Callable
from dataclasses import dataclass
from enum import Enum

class BridgeStatus(Enum):
    """Bridge connection status"""
    DISCONNECTED = "disconnected"
    CONNECTING = "connecting"
    CONNECTED = "connected"
    ERROR = "error"


@dataclass
class SimulationState:
    """Cached simulation state"""
    tick: int
    season: str
    population_size: int
    global_workspace: float
    external_signal: float
    timestamp: float
    
    def is_stale(self, max_age: float = 5.0) -> bool:
        """Check if state is too old"""
        return time.time() - self.timestamp > max_age


class AsyncJuliaBridge:
    """Non-blocking Julia bridge with caching"""
    
    def __init__(self, julia_cmd: str = "julia", script: str = "itheris.jl"):
        self.status = BridgeStatus.DISCONNECTED
        self.proc: Optional[subprocess.Popen] = None
        self.out_queue = queue.Queue()
        self.err_queue = queue.Queue()
        
        # Cached state
        self.cached_state: Optional[SimulationState] = None
        self.last_tick_time = time.time()
        
        # Async control
        self._alive = False
        self._lock = threading.Lock()
        self._callbacks: Dict[str, Callable] = {}
        
        # Start connection
        self._connect(julia_cmd, script)
    
    def _connect(self, julia_cmd: str, script: str):
        """Start Julia process"""
        try:
            self.status = BridgeStatus.CONNECTING
            
            self.proc = subprocess.Popen(
                [julia_cmd, "--startup-file=no", "--color=no", script],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                bufsize=1,
            )
            
            self._alive = True
            
            # Start reader threads
            threading.Thread(target=self._stdout_reader, daemon=True).start()
            threading.Thread(target=self._stderr_reader, daemon=True).start()
            
            # Wait for ready signal
            self._wait_for_ready(timeout=30.0)
            
            self.status = BridgeStatus.CONNECTED
            
        except Exception as e:
            self.status = BridgeStatus.ERROR
            raise RuntimeError(f"Failed to connect to Julia: {e}")
    
    def _stdout_reader(self):
        """Read stdout in background"""
        try:
            for line in self.proc.stdout:
                self.out_queue.put(line.rstrip())
        except Exception:
            pass
        finally:
            self._alive = False
    
    def _stderr_reader(self):
        """Read stderr in background"""
        try:
            for line in self.proc.stderr:
                self.err_queue.put(line.rstrip())
        except Exception:
            pass
    
    def _wait_for_ready(self, timeout: float):
        """Wait for Julia to be ready"""
        start = time.time()
        while time.time() - start < timeout:
            if not self.err_queue.empty():
                line = self.err_queue.get()
                if "Info" not in line:
                    print(f"[JULIA] {line}")
            time.sleep(0.1)
    
    def _send_command(self, cmd: str) -> bool:
        """Send command to Julia"""
        if not self._alive or not self.proc:
            return False
        
        try:
            with self._lock:
                self.proc.stdin.write(cmd + "\n")
                self.proc.stdin.flush()
            return True
        except Exception:
            self._alive = False
            self.status = BridgeStatus.ERROR
            return False
    
    def _read_response(self, timeout: float = 2.0) -> Optional[Dict[str, Any]]:
        """Read JSON response from Julia"""
        start = time.time()
        while time.time() - start < timeout:
            try:
                line = self.out_queue.get(timeout=0.1)
                if line.startswith("{"):
                    return json.loads(line)
            except queue.Empty:
                continue
            except json.JSONDecodeError:
                continue
        return None
    
    async def tick_async(self, n: int = 1) -> Optional[Dict[str, Any]]:
        """Async tick simulation"""
        loop = asyncio.get_event_loop()
        return await loop.run_in_executor(None, self._tick_sync, n)
    
    def _tick_sync(self, n: int) -> Optional[Dict[str, Any]]:
        """Synchronous tick"""
        if not self._send_command(f'println(JSON.json(ItherisBridge.tick!(env, population, {n})))'):
            return None
        
        response = self._read_response()
        if response:
            self._update_cached_state(response)
        
        return response
    
    def _update_cached_state(self, state: Dict[str, Any]):
        """Update cached state from response"""
        if state and "tick" in state:
            self.cached_state = SimulationState(
                tick=state.get("tick", 0),
                season=state.get("season", "UNKNOWN"),
                population_size=state.get("population_size", 0),
                global_workspace=state.get("global_workspace", 0),
                external_signal=state.get("external_signal", 0),
                timestamp=time.time()
            )
    
    async def get_state_async(self, allow_stale: bool = True) -> Optional[Dict[str, Any]]:
        """Get simulation state (may return cached)"""
        # Return cached if fresh enough
        if allow_stale and self.cached_state and not self.cached_state.is_stale():
            return {
                "tick": self.cached_state.tick,
                "season": self.cached_state.season,
                "population_size": self.cached_state.population_size,
                "global_workspace": self.cached_state.global_workspace,
                "external_signal": self.cached_state.external_signal
            }
        
        # Fetch fresh state
        loop = asyncio.get_event_loop()
        return await loop.run_in_executor(None, self._get_state_sync)
    
    def _get_state_sync(self) -> Optional[Dict[str, Any]]:
        """Synchronous get state"""
        if not self._send_command('println(JSON.json(ItherisBridge.get_world_state(env, population)))'):
            return None
        
        response = self._read_response()
        if response:
            self._update_cached_state(response)
        
        return response
    
    async def inject_signal_async(self, value: float) -> bool:
        """Async inject signal"""
        loop = asyncio.get_event_loop()
        return await loop.run_in_executor(None, self._inject_signal_sync, value)
    
    def _inject_signal_sync(self, value: float) -> bool:
        """Synchronous inject signal"""
        if not self._send_command(f'println(JSON.json(ItherisBridge.inject_signal!(env, {float(value)})))'):
            return False
        
        response = self._read_response()
        return bool(response)
    
    def is_alive(self) -> bool:
        """Check if bridge is alive"""
        return self._alive and self.status == BridgeStatus.CONNECTED
    
    def shutdown(self):
        """Shutdown Julia process"""
        if self.proc and self._alive:
            try:
                self.proc.stdin.close()
                self.proc.terminate()
                self.proc.wait(timeout=5)
            except Exception:
                if self.proc:
                    self.proc.kill()
            finally:
                self._alive = False
                self.status = BridgeStatus.DISCONNECTED
    
    def get_cached_state(self) -> Optional[SimulationState]:
        """Get cached state (instant, no I/O)"""
        return self.cached_state


class BackgroundSimulation:
    """Run simulation continuously in background"""
    
    def __init__(self, bridge: AsyncJuliaBridge, ticks_per_second: int = 10):
        self.bridge = bridge
        self.ticks_per_second = ticks_per_second
        self.running = False
        self._task: Optional[asyncio.Task] = None
    
    async def start(self):
        """Start background simulation"""
        if self.running:
            return
        
        self.running = True
        self._task = asyncio.create_task(self._simulation_loop())
    
    async def stop(self):
        """Stop background simulation"""
        self.running = False
        if self._task:
            self._task.cancel()
            try:
                await self._task
            except asyncio.CancelledError:
                pass
    
    async def _simulation_loop(self):
        """Main simulation loop"""
        interval = 1.0 / self.ticks_per_second
        
        while self.running:
            try:
                await self.bridge.tick_async(n=1)
                await asyncio.sleep(interval)
            except asyncio.CancelledError:
                break
            except Exception as e:
                print(f"[SIMULATION] Error: {e}")
                await asyncio.sleep(1.0)


# Convenience wrapper that matches old interface
class ItherisBridgeAsync:
    """Async bridge wrapper with sync-like interface"""
    
    def __init__(self, julia_cmd: str = "julia", script: str = "itheris.jl"):
        self.bridge = AsyncJuliaBridge(julia_cmd, script)
        self.background = BackgroundSimulation(self.bridge, ticks_per_second=10)
        self._loop: Optional[asyncio.AbstractEventLoop] = None
    
    def start_background(self):
        """Start background simulation"""
        if self._loop is None:
            self._loop = asyncio.new_event_loop()
            threading.Thread(target=self._run_loop, daemon=True).start()
            time.sleep(0.5)  # Let loop start
        
        asyncio.run_coroutine_threadsafe(self.background.start(), self._loop)
    
    def _run_loop(self):
        """Run event loop in thread"""
        asyncio.set_event_loop(self._loop)
        self._loop.run_forever()
    
    def tick(self, n: int = 1) -> Dict[str, Any]:
        """Sync tick (blocks)"""
        return self.bridge._tick_sync(n) or {}
    
    def world_state(self, allow_cached: bool = True) -> Dict[str, Any]:
        """Get world state (may use cache)"""
        if allow_cached:
            cached = self.bridge.get_cached_state()
            if cached and not cached.is_stale():
                return {
                    "tick": cached.tick,
                    "season": cached.season,
                    "population_size": cached.population_size,
                    "global_workspace": cached.global_workspace,
                    "external_signal": cached.external_signal
                }
        
        return self.bridge._get_state_sync() or {}
    
    def inject_signal(self, value: float) -> bool:
        """Inject signal (sync)"""
        return self.bridge._inject_signal_sync(value)
    
    def is_alive(self) -> bool:
        """Check if simulation is running"""
        return self.bridge.is_alive()
    
    def shutdown(self):
        """Shutdown everything"""
        if self._loop:
            asyncio.run_coroutine_threadsafe(self.background.stop(), self._loop).result()
            self._loop.call_soon_threadsafe(self._loop.stop)
        
        self.bridge.shutdown()


if __name__ == "__main__":
    # Test async bridge
    print("Testing async bridge...")
    
    bridge = ItherisBridgeAsync(script="itheris.jl")
    
    print("Starting background simulation...")
    bridge.start_background()
    
    time.sleep(2)
    
    print("\nGetting state (should be cached):")
    for i in range(5):
        state = bridge.world_state(allow_cached=True)
        print(f"Tick {state.get('tick')}, Pop {state.get('population_size')}")
        time.sleep(0.5)
    
    print("\nShutting down...")
    bridge.shutdown()
