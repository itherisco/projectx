"""
Bridge.jl (Python Implementation)
==================================
Handles communication between Python control systems and Itheris.jl core.
Manages both external (API, voice) and internal (system) communication.
"""

import socket
import json
import time
import threading
from typing import Dict, Any, Optional
from datetime import datetime


class ItherisBridge:
    """Bridge for communicating with Itheris.jl core system"""
    
    def __init__(self, host: str = "localhost", port: int = 9999):
        self.host = host
        self.port = port
        self.socket: Optional[socket.socket] = None
        self.connected = False
        self.last_response = None
        self.response_lock = threading.Lock()
        
    def connect(self) -> bool:
        """Establish connection to Itheris.jl"""
        try:
            self.socket = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            self.socket.connect((self.host, self.port))
            self.connected = True
            print(f"✓ Connected to Itheris core at {self.host}:{self.port}")
            return True
        except Exception as e:
            print(f"✗ Failed to connect to Itheris core: {e}")
            self.connected = False
            return False
    
    def disconnect(self):
        """Close connection to Itheris.jl"""
        if self.socket:
            self.socket.close()
            self.connected = False
            print("✓ Disconnected from Itheris core")
    
    def send_command(self, command_type: str, **kwargs) -> Dict[str, Any]:
        """Send command to Itheris.jl and await response"""
        if not self.connected:
            return {"status": "error", "message": "Not connected to Itheris core"}
        
        command = {
            "type": command_type,
            "timestamp": datetime.now().isoformat(),
            **kwargs
        }
        
        try:
            # Send command
            command_json = json.dumps(command) + "\n"
            self.socket.sendall(command_json.encode('utf-8'))
            
            # Receive response
            response_data = self.socket.recv(4096).decode('utf-8')
            response = json.loads(response_data.strip())
            
            with self.response_lock:
                self.last_response = response
            
            return response
        except Exception as e:
            return {"status": "error", "message": f"Communication error: {str(e)}"}
    
    def run_cycle(self) -> Dict[str, Any]:
        """Execute one simulation cycle"""
        return self.send_command("cycle")
    
    def query_status(self) -> Dict[str, Any]:
        """Query current world status"""
        return self.send_command("query")
    
    def inject_knowledge(self, amount: float = 5.0) -> Dict[str, Any]:
        """Inject knowledge into the system"""
        return self.send_command("inject_knowledge", amount=amount)
    
    def spawn_agent(self) -> Dict[str, Any]:
        """Spawn a new agent"""
        return self.send_command("spawn_agent")
    
    def export_data(self) -> Dict[str, Any]:
        """Export complete world data"""
        return self.send_command("export")
    
    def translate_for_llm(self, world_state: Dict[str, Any]) -> str:
        """
        Translate Itheris world state into natural language for LLM processing.
        This is the key function for LLM integration.
        """
        try:
            template = f"""
ITHERIS SYSTEM STATUS REPORT
============================

World Development: {world_state.get('world_status', 'unknown').upper()}
Current Population: {world_state.get('population', 0)} agents
Simulation Cycles: {world_state.get('cycle_count', 0)}

KNOWLEDGE METRICS:
- Total Knowledge: {world_state.get('library', {}).get('knowledge', 0):.2f}
- Confidence Level: {world_state.get('library', {}).get('confidence', 0):.2f}
- Creativity Index: {world_state.get('library', {}).get('creativity', 0):.2f}
- Novelty Factor: {world_state.get('library', {}).get('novelty', 0):.2f}

SYSTEM PERSONALITY:
- Strategic Thinking: {world_state.get('system_personality', {}).get('strategic', 0):.2f}
- Logical Processing: {world_state.get('system_personality', {}).get('logical', 0):.2f}
- Humor Capacity: {world_state.get('system_personality', {}).get('humor', 0):.2f}
- Friendliness: {world_state.get('system_personality', {}).get('friendliness', 0):.2f}

ACCUMULATED WISDOM: {world_state.get('knowledge_accumulated', 0):.2f}

The system is operating {'optimally' if world_state.get('population', 0) > 5 else 'in survival mode'}.
Recommendation: {'Continue current trajectory' if world_state.get('world_status') != 'primitive' else 'Consider knowledge injection'}.
"""
            return template.strip()
        except Exception as e:
            return f"Error translating world state: {str(e)}"
    
    def translate_from_llm(self, llm_response: str) -> Dict[str, Any]:
        """
        Parse LLM response and convert to Itheris commands.
        Extracts actionable commands from natural language.
        """
        commands = []
        
        # Simple keyword-based command extraction
        llm_lower = llm_response.lower()
        
        if "inject knowledge" in llm_lower or "add knowledge" in llm_lower:
            commands.append({"type": "inject_knowledge", "amount": 10.0})
        
        if "spawn agent" in llm_lower or "create agent" in llm_lower:
            commands.append({"type": "spawn_agent"})
        
        if "run cycle" in llm_lower or "simulate" in llm_lower:
            commands.append({"type": "cycle"})
        
        if "export" in llm_lower or "save data" in llm_lower:
            commands.append({"type": "export"})
        
        return {
            "parsed_commands": commands,
            "original_response": llm_response,
            "command_count": len(commands)
        }


class ExternalBridge:
    """Handles external communication (API, voice input)"""
    
    def __init__(self, itheris_bridge: ItherisBridge):
        self.itheris = itheris_bridge
        self.external_log = []
    
    def process_voice_input(self, voice_data: str) -> Dict[str, Any]:
        """Process voice input and route to Itheris"""
        log_entry = {
            "timestamp": datetime.now().isoformat(),
            "type": "voice",
            "input": voice_data,
            "status": "processing"
        }
        
        # Simple voice command processing
        voice_lower = voice_data.lower()
        
        if "status" in voice_lower or "how are you" in voice_lower:
            response = self.itheris.query_status()
            log_entry["action"] = "status_query"
            log_entry["response"] = response
        
        elif "help" in voice_lower or "assist" in voice_lower:
            # Inject knowledge boost
            response = self.itheris.inject_knowledge(5.0)
            log_entry["action"] = "knowledge_injection"
            log_entry["response"] = response
        
        elif "evolve" in voice_lower or "grow" in voice_lower:
            # Run multiple cycles
            responses = []
            for _ in range(5):
                responses.append(self.itheris.run_cycle())
            log_entry["action"] = "evolution_burst"
            log_entry["response"] = responses[-1]
        
        else:
            log_entry["action"] = "unrecognized"
            log_entry["response"] = {"status": "warning", "message": "Command not recognized"}
        
        log_entry["status"] = "completed"
        self.external_log.append(log_entry)
        
        return log_entry
    
    def process_api_request(self, api_data: Dict[str, Any]) -> Dict[str, Any]:
        """Process API request and route to Itheris"""
        log_entry = {
            "timestamp": datetime.now().isoformat(),
            "type": "api",
            "input": api_data,
            "status": "processing"
        }
        
        command = api_data.get("command")
        
        if command == "query":
            response = self.itheris.query_status()
        elif command == "cycle":
            cycles = api_data.get("cycles", 1)
            response = None
            for _ in range(cycles):
                response = self.itheris.run_cycle()
        elif command == "inject":
            amount = api_data.get("amount", 5.0)
            response = self.itheris.inject_knowledge(amount)
        elif command == "spawn":
            response = self.itheris.spawn_agent()
        elif command == "export":
            response = self.itheris.export_data()
        else:
            response = {"status": "error", "message": "Unknown API command"}
        
        log_entry["response"] = response
        log_entry["status"] = "completed"
        self.external_log.append(log_entry)
        
        return log_entry
    
    def get_log(self, limit: int = 50) -> list:
        """Retrieve external communication log"""
        return self.external_log[-limit:]


# ============================================================================
# DEMONSTRATION
# ============================================================================

def demo_bridge():
    """Demonstrate bridge functionality"""
    print("\n" + "="*80)
    print("ITHERIS BRIDGE DEMONSTRATION")
    print("="*80 + "\n")
    
    # Create bridge
    bridge = ItherisBridge()
    
    print("Step 1: Connecting to Itheris core...")
    if not bridge.connect():
        print("✗ Failed to connect. Ensure Itheris.jl is running.")
        return
    
    time.sleep(1)
    
    print("\nStep 2: Querying initial status...")
    status = bridge.query_status()
    print(f"Response: {json.dumps(status, indent=2)}")
    
    time.sleep(1)
    
    print("\nStep 3: Translating for LLM...")
    llm_text = bridge.translate_for_llm(status)
    print(llm_text)
    
    time.sleep(1)
    
    print("\nStep 4: Running simulation cycles...")
    for i in range(3):
        result = bridge.run_cycle()
        print(f"  Cycle {i+1}: {result.get('status')} - Cycle #{result.get('cycle', 0)}")
        time.sleep(0.5)
    
    print("\nStep 5: Testing external bridge...")
    external = ExternalBridge(bridge)
    
    voice_result = external.process_voice_input("Itheris, what's your status?")
    print(f"Voice input processed: {voice_result['action']}")
    
    api_result = external.process_api_request({"command": "inject", "amount": 15.0})
    print(f"API request processed: {api_result['response']['status']}")
    
    time.sleep(1)
    
    print("\nStep 6: Final status query...")
    final_status = bridge.query_status()
    print(f"Population: {final_status.get('population')}")
    print(f"Knowledge: {final_status.get('library', {}).get('knowledge', 0):.2f}")
    print(f"World Status: {final_status.get('world_status')}")
    
    print("\n✓ Bridge demonstration completed")
    bridge.disconnect()


if __name__ == "__main__":
    demo_bridge()
