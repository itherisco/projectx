"""
main.py - Itheris Main Controller
==================================
Remotely activates Itheris, synchronizes system files, enables voice control,
and provides API control switching. This is the primary entry point for the
entire Itheris system.
"""

import sys
import time
import threading
import subprocess
from pathlib import Path
from typing import Optional, Dict, Any
import json

# Import Itheris components
try:
    from Bridge import ItherisBridge, ExternalBridge
    from Memory import MemoryStore
    from Control import ControlSystem
except ImportError:
    print("⚠ Warning: Some Itheris modules not found. Ensure all files are present.")
    print("   Required: Bridge.py, Memory.py, Control.py")
    sys.exit(1)


class ItherisMainController:
    """
    Main controller for the entire Itheris system.
    Orchestrates all components and provides unified interface.
    """
    
    def __init__(self):
        self.itheris_process: Optional[subprocess.Popen] = None
        self.bridge: Optional[ItherisBridge] = None
        self.external_bridge: Optional[ExternalBridge] = None
        self.memory: Optional[MemoryStore] = None
        self.control: Optional[ControlSystem] = None
        
        self.running = False
        self.auto_cycle = False
        self.cycle_interval = 2.0  # seconds between auto cycles
        
        self.status = {
            "initialized": False,
            "itheris_running": False,
            "bridge_connected": False,
            "mode": "idle"
        }
    
    def initialize(self):
        """Initialize all Itheris components"""
        print("\n" + "="*80)
        print("🧠 ITHERIS SYSTEM INITIALIZATION")
        print("="*80 + "\n")
        
        print("Step 1: Initializing memory system...")
        self.memory = MemoryStore()
        print("✓ Memory system initialized\n")
        
        print("Step 2: Initializing control system...")
        self.control = ControlSystem(memory_store=self.memory)
        print("✓ Control system initialized\n")
        
        print("Step 3: Starting Itheris core (Itheris.jl)...")
        if not self._start_itheris_core():
            print("✗ Failed to start Itheris core")
            return False
        print("✓ Itheris core started\n")
        
        print("Step 4: Establishing bridge connection...")
        time.sleep(2)  # Give Julia time to start
        self.bridge = ItherisBridge()
        if not self.bridge.connect():
            print("✗ Failed to connect bridge")
            self._stop_itheris_core()
            return False
        print("✓ Bridge connected\n")
        
        print("Step 5: Initializing external bridge...")
        self.external_bridge = ExternalBridge(self.bridge)
        print("✓ External bridge initialized\n")
        
        self.status["initialized"] = True
        self.status["itheris_running"] = True
        self.status["bridge_connected"] = True
        self.running = True
        
        # Store initialization in memory
        self.memory.store_interaction({
            "type": "system_initialization",
            "timestamp": time.time(),
            "status": "success"
        }, category="episodic")
        
        print("="*80)
        print("✓ ITHERIS SYSTEM FULLY OPERATIONAL")
        print("="*80 + "\n")
        
        return True
    
    def _start_itheris_core(self) -> bool:
        """Start the Itheris.jl Julia process"""
        try:
            # Check if Itheris.jl exists
            itheris_path = Path("Itheris.jl")
            if not itheris_path.exists():
                print(f"✗ Itheris.jl not found at {itheris_path.absolute()}")
                return False
            
            # Start Julia process
            self.itheris_process = subprocess.Popen(
                ["julia", str(itheris_path)],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True
            )
            
            self.status["itheris_running"] = True
            return True
        except Exception as e:
            print(f"✗ Error starting Itheris core: {e}")
            return False
    
    def _stop_itheris_core(self):
        """Stop the Itheris.jl Julia process"""
        if self.itheris_process:
            self.itheris_process.terminate()
            self.itheris_process.wait(timeout=5)
            self.status["itheris_running"] = False
            print("✓ Itheris core stopped")
    
    def shutdown(self):
        """Gracefully shutdown all Itheris components"""
        print("\n🔴 Initiating Itheris shutdown...")
        
        self.running = False
        self.auto_cycle = False
        
        # Save memory
        if self.memory:
            print("  Saving memory...")
            self.memory.save_memory()
        
        # Disconnect bridge
        if self.bridge:
            print("  Disconnecting bridge...")
            self.bridge.disconnect()
        
        # Stop Itheris core
        print("  Stopping Itheris core...")
        self._stop_itheris_core()
        
        # Log shutdown
        if self.memory:
            self.memory.store_interaction({
                "type": "system_shutdown",
                "timestamp": time.time(),
                "status": "graceful"
            }, category="episodic")
        
        print("✓ Itheris shutdown complete\n")
    
    def execute_command(self, command_str: str) -> Dict[str, Any]:
        """
        Execute a command through the control system.
        This is the safe, validated entry point for all commands.
        """
        if not self.status["initialized"]:
            return {"status": "error", "message": "Itheris not initialized"}
        
        # Parse command
        command = self._parse_command(command_str)
        
        # Validate with control system
        is_valid, error = self.control.validate_command(command)
        if not is_valid:
            return {"status": "error", "message": error}
        
        # Apply safety constraints
        safe_command = self.control.apply_safety_constraints(command)
        
        # Execute through bridge
        result = self._execute_bridge_command(safe_command)
        
        # Store in memory
        self.memory.store_interaction({
            "type": "command_execution",
            "command": command_str,
            "result": result
        }, category="short_term")
        
        return result
    
    def _parse_command(self, command_str: str) -> Dict[str, Any]:
        """Parse natural language command string"""
        cmd_lower = command_str.lower().strip()
        
        if cmd_lower in ["status", "query", "what's the status"]:
            return {"type": "query"}
        
        elif "run" in cmd_lower and "cycle" in cmd_lower:
            # Extract number if present
            import re
            match = re.search(r'\d+', cmd_lower)
            cycles = int(match.group()) if match else 1
            return {"type": "cycle", "cycles": cycles}
        
        elif "inject" in cmd_lower and "knowledge" in cmd_lower:
            # Extract amount if present
            import re
            match = re.search(r'(\d+\.?\d*)', cmd_lower)
            amount = float(match.group()) if match else 5.0
            return {"type": "inject_knowledge", "amount": amount}
        
        elif "spawn" in cmd_lower and "agent" in cmd_lower:
            return {"type": "spawn_agent"}
        
        elif "export" in cmd_lower:
            return {"type": "export"}
        
        else:
            return {"type": "unknown", "raw": command_str}
    
    def _execute_bridge_command(self, command: Dict[str, Any]) -> Dict[str, Any]:
        """Execute command through appropriate bridge"""
        cmd_type = command["type"]
        
        if cmd_type == "query":
            return self.bridge.query_status()
        elif cmd_type == "cycle":
            cycles = command.get("cycles", 1)
            result = None
            for _ in range(cycles):
                result = self.bridge.run_cycle()
            return result
        elif cmd_type == "inject_knowledge":
            return self.bridge.inject_knowledge(command.get("amount", 5.0))
        elif cmd_type == "spawn_agent":
            return self.bridge.spawn_agent()
        elif cmd_type == "export":
            return self.bridge.export_data()
        else:
            return {"status": "error", "message": f"Unknown command type: {cmd_type}"}
    
    def process_voice_input(self, voice_text: str) -> str:
        """Process voice input through the system"""
        if not self.status["initialized"]:
            return "Itheris is not initialized yet."
        
        # Log voice input
        self.memory.store_interaction({
            "type": "voice_input",
            "content": voice_text
        }, category="short_term")
        
        # Process through external bridge
        result = self.external_bridge.process_voice_input(voice_text)
        
        # Get current status for context
        status = self.bridge.query_status()
        
        # Generate strategic response
        response = self.control.generate_strategic_response(status)
        
        return response
    
    def enable_auto_cycle(self, interval: float = 2.0):
        """Enable automatic simulation cycling"""
        self.auto_cycle = True
        self.cycle_interval = interval
        
        def auto_cycle_thread():
            while self.auto_cycle and self.running:
                self.bridge.run_cycle()
                time.sleep(self.cycle_interval)
        
        threading.Thread(target=auto_cycle_thread, daemon=True).start()
        print(f"✓ Auto-cycle enabled (interval: {interval}s)")
    
    def disable_auto_cycle(self):
        """Disable automatic simulation cycling"""
        self.auto_cycle = False
        print("✓ Auto-cycle disabled")
    
    def get_system_status(self) -> Dict[str, Any]:
        """Get comprehensive system status"""
        status = self.status.copy()
        
        if self.bridge and self.status["bridge_connected"]:
            world_status = self.bridge.query_status()
            status["world"] = world_status
        
        if self.memory:
            status["memory"] = self.memory.get_memory_stats()
        
        if self.control:
            status["control"] = self.control.get_control_status()
        
        return status
    
    def interactive_mode(self):
        """Run Itheris in interactive command-line mode"""
        print("\n" + "="*80)
        print("🎯 ITHERIS INTERACTIVE MODE")
        print("="*80)
        print("\nAvailable commands:")
        print("  status          - Query system status")
        print("  cycle [n]       - Run n simulation cycles")
        print("  inject [n]      - Inject n units of knowledge")
        print("  spawn           - Spawn a new agent")
        print("  export          - Export world data")
        print("  auto on/off     - Enable/disable auto-cycling")
        print("  memory stats    - Show memory statistics")
        print("  control status  - Show control system status")
        print("  help            - Show this help")
        print("  exit            - Shutdown Itheris")
        print("="*80 + "\n")
        
        while self.running:
            try:
                user_input = input("itheris> ").strip()
                
                if not user_input:
                    continue
                
                if user_input.lower() in ["exit", "quit", "shutdown"]:
                    break
                
                elif user_input.lower() == "help":
                    print("See available commands above")
                    continue
                
                elif user_input.lower().startswith("auto"):
                    if "on" in user_input.lower():
                        self.enable_auto_cycle()
                    else:
                        self.disable_auto_cycle()
                    continue
                
                elif user_input.lower() == "memory stats":
                    stats = self.memory.get_memory_stats()
                    print(json.dumps(stats, indent=2))
                    continue
                
                elif user_input.lower() == "control status":
                    status = self.control.get_control_status()
                    print(json.dumps(status, indent=2))
                    continue
                
                # Execute command
                result = self.execute_command(user_input)
                
                # Display result
                if result.get("status") == "error":
                    print(f"✗ Error: {result.get('message')}")
                else:
                    # Format and display based on command type
                    if "world_status" in result:
                        print(f"\n📊 Status: {result['world_status']}")
                        print(f"👥 Population: {result['population']}")
                        print(f"🧠 Knowledge: {result.get('library', {}).get('knowledge', 0):.2f}")
                        print(f"⚡ Cycle: {result['cycle_count']}\n")
                    else:
                        print(f"✓ {json.dumps(result, indent=2)}")
                
            except KeyboardInterrupt:
                print("\n\nInterrupted by user")
                break
            except Exception as e:
                print(f"✗ Error: {e}")
        
        self.shutdown()


# ============================================================================
# MAIN EXECUTION
# ============================================================================

def main():
    """Main entry point for Itheris system"""
    
    # Create main controller
    controller = ItherisMainController()
    
    # Initialize system
    if not controller.initialize():
        print("✗ Failed to initialize Itheris")
        return 1
    
    # Run in interactive mode
    try:
        controller.interactive_mode()
    except Exception as e:
        print(f"✗ Fatal error: {e}")
        controller.shutdown()
        return 1
    
    return 0


if __name__ == "__main__":
    sys.exit(main())
