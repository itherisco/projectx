#!/usr/bin/env python3
"""
ITHERIS HTTP API Client

Provides REST API communication with the ITHERIS daemon for:
- System status and health monitoring
- Capability execution
- Process/file/network management
- Security policy controls
- Brain/kernel configuration

Author: ITHERIS Architecture Team
Version: 3.0.0

Endpoint Implementation Status:
IMPLEMENTED (Daemon Ready):
  - /health, /stats, /api/status
  - /api/capabilities, /api/actions, /api/log
  - /api/approve, /api/recovery, /api/task/recon

STUBS (Require Daemon Implementation):
  - /api/system/processes/* - Process management
  - /api/fs/* - File system operations
  - /api/network/* - Network management
  - /api/iot/* - IoT device control
  - /api/brain/* - Brain configuration
  - /api/kernel/* - Kernel configuration
  - /api/security/* - Security policy management

Note: Stub endpoints will return 404 or connection errors until implemented in itheris-daemon.
"""

import requests
import json
import os
from typing import Optional, Dict, List, Any, Callable
from dataclasses import dataclass
from datetime import datetime
import threading
import time


@dataclass
class APIResponse:
    """Standard API response wrapper"""
    success: bool
    data: Optional[Dict[str, Any]] = None
    error: Optional[str] = None
    status_code: int = 200
    timestamp: str = ""

    def __post_init__(self):
        if not self.timestamp:
            self.timestamp = datetime.now().isoformat()


class ItherisAPIClient:
    """
    HTTP client for ITHERIS daemon REST API
    
    Provides synchronous and asynchronous methods for all daemon endpoints.
    Includes connection health monitoring and automatic retry logic.
    """
    
    def __init__(self, base_url: str = "http://localhost:8080", timeout: int = 30):
        self.base_url = base_url.rstrip('/')
        self.timeout = timeout
        self.session = requests.Session()
        self.session.headers.update({
            'Content-Type': 'application/json',
            'Accept': 'application/json'
        })
        
        # Connection state
        self._connected = False
        self._last_health_check = 0
        self._health_check_interval = 5  # seconds
        self._health_listeners: List[Callable[[bool], None]] = []
        
        # Background health monitor
        self._health_monitor_thread: Optional[threading.Thread] = None
        self._stop_monitor = threading.Event()
        
    def start_health_monitor(self):
        """Start background health monitoring"""
        if self._health_monitor_thread and self._health_monitor_thread.is_alive():
            return
            
        self._stop_monitor.clear()
        self._health_monitor_thread = threading.Thread(
            target=self._health_monitor_loop,
            daemon=True,
            name="itheris-api-health"
        )
        self._health_monitor_thread.start()
        
    def stop_health_monitor(self):
        """Stop background health monitoring"""
        self._stop_monitor.set()
        if self._health_monitor_thread:
            self._health_monitor_thread.join(timeout=2)
            
    def _health_monitor_loop(self):
        """Background thread for health monitoring"""
        while not self._stop_monitor.is_set():
            try:
                response = self.health_check()
                was_connected = self._connected
                self._connected = response.success
                
                # Notify listeners on state change
                if was_connected != self._connected:
                    for listener in self._health_listeners:
                        try:
                            listener(self._connected)
                        except Exception:
                            pass
                            
                self._last_health_check = time.time()
            except Exception:
                if self._connected:
                    self._connected = False
                    for listener in self._health_listeners:
                        try:
                            listener(False)
                        except Exception:
                            pass
                            
            time.sleep(self._health_check_interval)
            
    def add_health_listener(self, callback: Callable[[bool], None]):
        """Add callback for connection state changes"""
        self._health_listeners.append(callback)
        
    def remove_health_listener(self, callback: Callable[[bool], None]):
        """Remove health listener callback"""
        if callback in self._health_listeners:
            self._health_listeners.remove(callback)
            
    @property
    def is_connected(self) -> bool:
        """Check if daemon is connected"""
        return self._connected
    
    def _make_request(self, method: str, endpoint: str, 
                      data: Optional[Dict] = None,
                      params: Optional[Dict] = None,
                      retry: int = 3) -> APIResponse:
        """Make HTTP request with retry logic"""
        url = f"{self.base_url}{endpoint}"
        
        for attempt in range(retry):
            try:
                if method == 'GET':
                    response = self.session.get(url, params=params, timeout=self.timeout)
                elif method == 'POST':
                    response = self.session.post(url, json=data, params=params, timeout=self.timeout)
                elif method == 'PUT':
                    response = self.session.put(url, json=data, timeout=self.timeout)
                elif method == 'DELETE':
                    response = self.session.delete(url, timeout=self.timeout)
                else:
                    return APIResponse(False, error=f"Unsupported method: {method}", status_code=0)
                
                # Parse response
                try:
                    response_data = response.json() if response.text else {}
                except json.JSONDecodeError:
                    response_data = {"raw": response.text}
                
                if response.status_code < 400:
                    return APIResponse(True, data=response_data, status_code=response.status_code)
                else:
                    error_msg = response_data.get('error', response_data.get('message', f"HTTP {response.status_code}"))
                    return APIResponse(False, data=response_data, error=error_msg, status_code=response.status_code)
                    
            except requests.exceptions.ConnectionError:
                if attempt < retry - 1:
                    time.sleep(0.5 * (attempt + 1))
                    continue
                return APIResponse(False, error="Connection refused - daemon may not be running", status_code=0)
                
            except requests.exceptions.Timeout:
                if attempt < retry - 1:
                    time.sleep(0.5 * (attempt + 1))
                    continue
                return APIResponse(False, error="Request timeout", status_code=0)
                
            except Exception as e:
                return APIResponse(False, error=str(e), status_code=0)
                
        return APIResponse(False, error="Max retries exceeded", status_code=0)
    
    # =========================================================================
    # HEALTH & STATUS ENDPOINTS
    # =========================================================================
    
    def health_check(self) -> APIResponse:
        """GET /health - Basic health check"""
        return self._make_request('GET', '/health')
    
    def get_stats(self) -> APIResponse:
        """GET /stats - Basic system statistics"""
        return self._make_request('GET', '/stats')
    
    def get_status(self, extended: bool = True) -> APIResponse:
        """GET /api/status?extended=true - Detailed system status"""
        return self._make_request('GET', '/api/status', params={'extended': 'true' if extended else 'false'})
    
    def get_info(self) -> APIResponse:
        """GET /api/info - API information and available endpoints"""
        return self._make_request('GET', '/api/info')
    
    # =========================================================================
    # CAPABILITY ENDPOINTS
    # =========================================================================
    
    def get_capabilities(self) -> APIResponse:
        """GET /api/capabilities - List all available capabilities"""
        return self._make_request('GET', '/api/capabilities')
    
    def approve_action(self, action_type: str, target: str, 
                       risk_level: int = 1, 
                       requested_by: str = "gui_control_center") -> APIResponse:
        """POST /api/approve - Submit action for approval"""
        data = {
            "action_type": action_type,
            "target": target,
            "risk_level": risk_level,
            "requested_by": requested_by,
            "timestamp": datetime.utcnow().isoformat() + "Z"
        }
        return self._make_request('POST', '/api/approve', data=data)
    
    # =========================================================================
    # ACTION LOG ENDPOINTS
    # =========================================================================
    
    def get_actions(self, limit: int = 50, approved: Optional[bool] = None) -> APIResponse:
        """GET /api/actions?limit=50&approved=true - Query recent actions"""
        params = {'limit': limit}
        if approved is not None:
            params['approved'] = 'true' if approved else 'false'
        return self._make_request('GET', '/api/actions', params=params)
    
    def get_decision_log(self, limit: int = 100) -> APIResponse:
        """GET /api/log?limit=100 - Get kernel decision log"""
        return self._make_request('GET', '/api/log', params={'limit': limit})
    
    # =========================================================================
    # SYSTEM CONTROL ENDPOINTS
    # =========================================================================
    
    def trigger_recovery(self, reason: str = "GUI manual trigger") -> APIResponse:
        """POST /api/recovery - Trigger recovery mode"""
        return self._make_request('POST', '/api/recovery', data={"reason": reason})
    
    def execute_recon(self, target: str) -> APIResponse:
        """POST /api/task/recon - Execute reconnaissance scan"""
        return self._make_request('POST', '/api/task/recon', data={"target": target})
    
    # =========================================================================
    # PROCESS MANAGEMENT ENDPOINTS (requires daemon implementation)
    # =========================================================================
    
    def get_processes(self) -> APIResponse:
        """GET /api/system/processes - List all processes"""
        return self._make_request('GET', '/api/system/processes')
    
    def kill_process(self, pid: int, force: bool = False) -> APIResponse:
        """POST /api/system/processes/{pid}/kill - Kill process"""
        data = {"force": force}
        return self._make_request('POST', f'/api/system/processes/{pid}/kill', data=data)
    
    def set_process_priority(self, pid: int, priority: int) -> APIResponse:
        """POST /api/system/processes/{pid}/priority - Set process priority"""
        data = {"priority": priority}
        return self._make_request('POST', f'/api/system/processes/{pid}/priority', data=data)
    
    # =========================================================================
    # FILE SYSTEM ENDPOINTS (requires daemon implementation)
    # =========================================================================
    
    def browse_directory(self, path: str = "/") -> APIResponse:
        """GET /api/fs/browse?path=/xxx - List directory contents"""
        return self._make_request('GET', '/api/fs/browse', params={'path': path})
    
    def read_file(self, file_path: str) -> APIResponse:
        """GET /api/fs/read?file=/xxx - Read file content"""
        return self._make_request('GET', '/api/fs/read', params={'file': file_path})
    
    def write_file(self, file_path: str, content: str) -> APIResponse:
        """POST /api/fs/write - Write file content"""
        data = {"path": file_path, "content": content}
        return self._make_request('POST', '/api/fs/write', data=data)
    
    def delete_file(self, path: str, secure: bool = False) -> APIResponse:
        """POST /api/fs/delete - Delete file or directory"""
        data = {"path": path, "secure": secure}
        return self._make_request('POST', '/api/fs/delete', data=data)
    
    def create_directory(self, path: str) -> APIResponse:
        """POST /api/fs/mkdir - Create directory"""
        data = {"path": path}
        return self._make_request('POST', '/api/fs/mkdir', data=data)
    
    # =========================================================================
    # NETWORK ENDPOINTS (requires daemon implementation)
    # =========================================================================
    
    def get_network_connections(self) -> APIResponse:
        """GET /api/network/connections - List active connections"""
        return self._make_request('GET', '/api/network/connections')
    
    def kill_connection(self, connection_id: str) -> APIResponse:
        """POST /api/network/connections/{id}/kill - Close connection"""
        return self._make_request('POST', f'/api/network/connections/{connection_id}/kill')
    
    def get_firewall_rules(self) -> APIResponse:
        """GET /api/network/firewall - Get firewall rules"""
        return self._make_request('GET', '/api/network/firewall')
    
    def update_firewall_rules(self, rules: List[Dict]) -> APIResponse:
        """POST /api/network/firewall/rules - Update firewall rules"""
        return self._make_request('POST', '/api/network/firewall/rules', data={"rules": rules})
    
    # =========================================================================
    # SECURITY ENDPOINTS (requires daemon implementation)
    # =========================================================================
    
    def get_blacklist(self) -> APIResponse:
        """GET /api/security/blacklist - Get blacklist entries"""
        return self._make_request('GET', '/api/security/blacklist')
    
    def update_blacklist(self, entries: List[str]) -> APIResponse:
        """POST /api/security/blacklist - Update blacklist"""
        return self._make_request('POST', '/api/security/blacklist', data={"entries": entries})
    
    def get_scope_rules(self) -> APIResponse:
        """GET /api/security/scope - Get scope rules"""
        return self._make_request('GET', '/api/security/scope')
    
    def ban_ip(self, ip: str, reason: str = "GUI ban") -> APIResponse:
        """POST /api/security/ip-ban - Ban IP address"""
        data = {"ip": ip, "reason": reason}
        return self._make_request('POST', '/api/security/ip-ban', data=data)
    
    # =========================================================================
    # IOT ENDPOINTS (requires daemon implementation)
    # =========================================================================
    
    def get_iot_devices(self) -> APIResponse:
        """GET /api/iot/devices - List IoT devices"""
        return self._make_request('GET', '/api/iot/devices')
    
    def send_device_command(self, device_id: str, command: str, params: Optional[Dict] = None) -> APIResponse:
        """POST /api/iot/devices/{id}/command - Send command to device"""
        data = {"command": command}
        if params:
            data["params"] = params
        return self._make_request('POST', f'/api/iot/devices/{device_id}/command', data=data)
    
    def pair_device(self, device_type: str, device_address: str) -> APIResponse:
        """POST /api/iot/devices/pair - Pair new device"""
        data = {"device_type": device_type, "address": device_address}
        return self._make_request('POST', '/api/iot/devices/pair', data=data)
    
    def unpair_device(self, device_id: str) -> APIResponse:
        """POST /api/iot/devices/{id}/unpair - Unpair device"""
        return self._make_request('POST', f'/api/iot/devices/{device_id}/unpair')
    
    # =========================================================================
    # BRAIN ENDPOINTS (requires daemon implementation)
    # =========================================================================
    
    def get_brain_config(self) -> APIResponse:
        """GET /api/brain/config - Get brain configuration"""
        return self._make_request('GET', '/api/brain/config')
    
    def update_brain_config(self, config: Dict[str, Any]) -> APIResponse:
        """POST /api/brain/config - Update brain configuration"""
        return self._make_request('POST', '/api/brain/config', data=config)
    
    def reset_brain_memory(self, confirm: bool = False) -> APIResponse:
        """POST /api/brain/reset - Reset brain memory"""
        data = {"confirm": confirm}
        return self._make_request('POST', '/api/brain/reset', data=data)
    
    def toggle_training_mode(self, enabled: bool) -> APIResponse:
        """POST /api/brain/training - Toggle training mode"""
        data = {"enabled": enabled}
        return self._make_request('POST', '/api/brain/training', data=data)
    
    def get_brain_health(self) -> APIResponse:
        """GET /api/brain/health - Get brain health diagnostics"""
        return self._make_request('GET', '/api/brain/health')
    
    # =========================================================================
    # KERNEL ENDPOINTS (requires daemon implementation)
    # =========================================================================
    
    def get_kernel_config(self) -> APIResponse:
        """GET /api/kernel/config - Get kernel configuration"""
        return self._make_request('GET', '/api/kernel/config')
    
    def update_kernel_config(self, config: Dict[str, Any]) -> APIResponse:
        """POST /api/kernel/config - Update kernel configuration"""
        return self._make_request('POST', '/api/kernel/config', data=config)
    
    def enable_capability(self, capability_id: str) -> APIResponse:
        """POST /api/kernel/capabilities/{id}/enable - Enable capability"""
        return self._make_request('POST', f'/api/kernel/capabilities/{capability_id}/enable')
    
    def disable_capability(self, capability_id: str) -> APIResponse:
        """POST /api/kernel/capabilities/{id}/disable - Disable capability"""
        return self._make_request('POST', f'/api/kernel/capabilities/{capability_id}/disable')
    
    def set_trust_level(self, level: int) -> APIResponse:
        """POST /api/kernel/trust - Set trust level (0-4)"""
        data = {"level": level}
        return self._make_request('POST', '/api/kernel/trust', data=data)
    
    def update_lep_params(self, veto_threshold: Optional[float] = None,
                          priority_weight: Optional[float] = None,
                          reward_weight: Optional[float] = None,
                          risk_weight: Optional[float] = None) -> APIResponse:
        """POST /api/kernel/lep - Update LEP parameters"""
        data = {}
        if veto_threshold is not None:
            data['veto_threshold'] = veto_threshold
        if priority_weight is not None:
            data['priority_weight'] = priority_weight
        if reward_weight is not None:
            data['reward_weight'] = reward_weight
        if risk_weight is not None:
            data['risk_weight'] = risk_weight
        return self._make_request('POST', '/api/kernel/lep', data=data)


# Global API client instance
_api_client: Optional[ItherisAPIClient] = None


def get_api_client(base_url: str = "http://localhost:8080") -> ItherisAPIClient:
    """Get or create global API client instance"""
    global _api_client
    if _api_client is None:
        _api_client = ItherisAPIClient(base_url)
    return _api_client


def reset_api_client():
    """Reset global API client instance"""
    global _api_client
    if _api_client:
        _api_client.stop_health_monitor()
    _api_client = None


if __name__ == "__main__":
    # Test the API client
    client = ItherisAPIClient()
    
    print("Testing Itheris API Client...")
    print("=" * 50)
    
    # Test health check
    response = client.health_check()
    print(f"Health Check: {'✓' if response.success else '✗'}")
    if response.success:
        print(f"  Status: {response.data}")
    else:
        print(f"  Error: {response.error}")
    
    print("=" * 50)
    print("API Client test complete.")
