#!/usr/bin/env python3
"""
ETHERIS Sovereign Gateway Wrapper - FastAPI Backend

A lightweight API gateway that translates HTTP requests to Unix socket IPC
communication with the Rust Warden daemon. This layer provides:
- Secure local-only API exposure
- JSON schema validation for all requests
- Action decision endpoints for kernel approval workflows
- System telemetry and status monitoring
"""

import asyncio
from fastapi import FastAPI, HTTPException, WebSocket, WebSocketDisconnect
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, Field
from typing import Optional, Dict, Any
import socket
import json
import os
import logging
from datetime import datetime

# Configure logging
logging.basicConfig(level=logging.INFO)
logger = logging.getLogger("itheris.wrapper")

# Socket path from environment or default
SOCKET_PATH = os.environ.get("ITHERIS_SOCKET_PATH", "/run/itheris/itheris_actions.sock")

# FastAPI app with metadata
app = FastAPI(
    title="ETHERIS Sovereign Gateway API",
    version="1.0.0",
    description="Local-only API wrapper for ITHERIS kernel IPC communication",
    docs_url="/api/docs",
    redoc_url="/api/redoc",
)

# CORS for local frontend only (Tauri/Electron)
app.add_middleware(
    CORSMiddleware,
    allow_origins=["http://localhost:3000", "tauri://localhost"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


# ============================================================================
# Pydantic Models
# ============================================================================

class ActionDecision(BaseModel):
    """Decision payload for approving or denying kernel actions."""
    action_id: str = Field(..., description="UUID of the intercepted action")
    approve: bool = Field(..., description="True to approve, False to deny")
    lep_token: Optional[str] = Field(None, description="Learning Enablement Proof token for high-risk actions")


class KernelAction(BaseModel):
    """Represents an action pending kernel decision."""
    action_id: str
    action_type: str
    target: str
    risk_level: str
    requested_by: str
    timestamp: str
    lep_required: bool = False


class SystemStatus(BaseModel):
    """System health and metrics response."""
    status: str
    warden_healthy: bool
    julia_connected: bool
    socket_exists: bool
    memory_percent: Optional[float] = None
    cpu_percent: Optional[float] = None
    last_heartbeat: Optional[str] = None


class CommandRequest(BaseModel):
    """Request to execute a cognitive command."""
    command: str = Field(..., description="Command to send to Julia Cortex")
    session_id: Optional[str] = "default"
    timeout: int = 30


class TelemetryData(BaseModel):
    """Telemetry metrics from the kernel."""
    phi: float = 0.0
    mcai: float = 0.0
    gws: float = 0.0
    wmc: float = 0.0
    bci: float = 0.0
    tcs: float = 0.0
    trust_level: str = "TRUST_LIMITED"
    cycle_count: int = 0
    alert_level: str = "normal"


# ============================================================================
# Socket Communication Layer
# ============================================================================

def send_socket_message(payload: Dict[str, Any], timeout: float = 5.0) -> Dict[str, Any]:
    """
    Send a JSON message to the ITHERIS Unix domain socket and return the response.
    
    Uses newline-delimited JSON protocol as per the Rust daemon specification.
    """
    if not os.path.exists(SOCKET_PATH):
        raise HTTPException(status_code=503, detail="ITHERIS Core Offline (Socket Missing)")
    
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(timeout)
    
    try:
        sock.connect(SOCKET_PATH)
        message = json.dumps(payload) + "\n"
        sock.sendall(message.encode('utf-8'))
        
        response_parts = []
        while True:
            try:
                chunk = sock.recv(4096)
                if not chunk:
                    break
                response_parts.append(chunk.decode('utf-8'))
            except socket.timeout:
                break
        
        response_text = ''.join(response_parts).strip()
        if response_text:
            return json.loads(response_text)
        return {"status": "error", "message": "Empty response"}
        
    except socket.timeout:
        raise HTTPException(status_code=504, detail="IPC Connection Timeout")
    except ConnectionRefusedError:
        raise HTTPException(status_code=503, detail="Connection Refused - Is the daemon running?")
    except Exception as e:
        logger.error(f"Socket communication error: {e}")
        raise HTTPException(status_code=500, detail=f"IPC Connection Failed: {str(e)}")
    finally:
        sock.close()


# ============================================================================
# API Endpoints
# ============================================================================

@app.get("/api/status", response_model=SystemStatus)
async def get_system_status():
    """
    Query the Warden daemon for system health status.
    
    Returns:
    - Warden health status
    - Julia brain connection state
    - System resource metrics
    - Last heartbeat timestamp
    """
    payload = {"command": "heartbeat", "energy": 1.0, "cycle": 1}
    
    try:
        response = send_socket_message(payload)
        
        # Get memory info from system
        memory_percent = None
        try:
            import psutil
            memory_percent = psutil.virtual_memory().percent
        except ImportError:
            pass
        
        return SystemStatus(
            status="online" if response.get("success") else "degraded",
            warden_healthy=response.get("success", False),
            julia_connected=True,  # If socket responded, Julia is connected
            socket_exists=True,
            memory_percent=memory_percent,
            last_heartbeat=datetime.utcnow().isoformat(),
        )
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Status check failed: {e}")
        return SystemStatus(
            status="offline",
            warden_healthy=False,
            julia_connected=False,
            socket_exists=False,
        )


@app.post("/api/action/respond")
async def respond_to_action(decision: ActionDecision):
    """
    Send an approve/deny decision back to the Rust Warden kernel.
    
    This endpoint is called by the frontend when the user clicks
    APPROVE or DENY on a Guard Intercept Modal.
    """
    payload = {
        "command": "action_decision",
        "action_id": decision.action_id,
        "status": "sanctioned" if decision.approve else "denied",
        "lep_token": decision.lep_token,
    }
    
    response = send_socket_message(payload)
    
    if response.get("status") in ["sanctioned", "denied"]:
        return {
            "success": True,
            "action_id": decision.action_id,
            "status": response.get("status"),
            "message": f"Action {decision.action_id[:8]}... {response.get('status')}"
        }
    
    raise HTTPException(status_code=400, detail=response.get("error", "Unknown error"))


@app.post("/api/command")
async def execute_command(request: CommandRequest):
    """
    Send a command to the Julia Cortex brain.
    
    This is the primary endpoint for the Command Terminal panel.
    Commands are routed through the Warden for approval.
    """
    payload = {
        "intent": "user_message",
        "target": request.command,
        "requested_by": "wrapper_api",
        "params": {"source": "dashboard", "session": request.session_id},
    }
    
    response = send_socket_message(payload)
    
    return {
        "success": response.get("status") == "sanctioned",
        "result": response.get("result", ""),
        "error": response.get("error"),
        "execution_id": response.get("execution_id"),
        "timestamp": response.get("timestamp"),
    }


@app.get("/api/telemetry", response_model=TelemetryData)
async def get_telemetry():
    """
    Get current consciousness metrics from the kernel.
    
    This endpoint provides the Telemetry Hub data sources.
    In production, this would stream via WebSocket.
    """
    # In production, this would pull from shared memory or SSE stream
    # For now, return default values with a note
    return TelemetryData(
        phi=0.75,
        mcai=0.82,
        gws=0.68,
        wmc=0.91,
        bci=0.55,
        tcs=0.73,
        trust_level="TRUST_ELEVATED",
        cycle_count=1247,
        alert_level="normal",
    )


@app.get("/api/intercept/pending")
async def get_pending_intercepts():
    """
    Get list of pending action approvals.
    
    This endpoint is polled by the frontend to display
    the Guard Intercept Modal when actions require LEP tokens.
    """
    # In production, this would query the kernel for pending decisions
    # For demonstration, return empty list
    return {
        "pending": [],
        "count": 0,
    }


@app.websocket("/ws/telemetry")
async def telemetry_ws(websocket: WebSocket):
    """
    WebSocket endpoint for real-time telemetry streaming.
    
    Provides continuous updates to the Telemetry Hub panel.
    """
    await websocket.accept()
    try:
        while True:
            # In production, this would stream from kernel events
            telemetry = TelemetryData(
                phi=0.75,
                mcai=0.82,
                gws=0.68,
                wmc=0.91,
                bci=0.55,
                tcs=0.73,
            )
            await websocket.send_json(telemetry.dict())
            await asyncio.sleep(1.0)
    except WebSocketDisconnect:
        logger.info("Telemetry WebSocket disconnected")


@app.websocket("/ws/intercept")
async def intercept_ws(websocket: WebSocket):
    """
    WebSocket endpoint for real-time action intercept notifications.
    
    Triggers the Guard Intercept Modal when the Warden detects
    a MISSING_LEP condition.
    """
    await websocket.accept()
    try:
        while True:
            # In production, this would listen for kernel events
            # For now, idle
            await asyncio.sleep(5.0)
    except WebSocketDisconnect:
        logger.info("Intercept WebSocket disconnected")


# ============================================================================
# Health Check
# ============================================================================

@app.get("/healthz")
async def health_check():
    """Simple health check for load balancers and monitoring."""
    return {"status": "healthy", "service": "itheris-wrapper"}


# ============================================================================
# Main Entry Point
# ============================================================================

if __name__ == "__main__":
    import uvicorn
    
    uvicorn.run(
        app,
        host="127.0.0.1",
        port=8000,
        log_level="info",
    )
