#!/usr/bin/env python3
"""
Black Box Audit Logger for GPIO Bridge

Implements immutable circular buffer logging for all hardware commands,
Warden veto events, emergency protocol activations, and autonomous
operation timeline during Sovereign Autonomy testing.

Features:
- Immutable append-only log
- Cryptographic integrity verification
- Warden veto event recording
- Emergency protocol logging
- 48-hour autonomous operation timeline
- JSONL format for easy parsing
"""

import os
import json
import time
import hashlib
import logging
from datetime import datetime, timedelta
from typing import Dict, Any, Optional, List
from pathlib import Path
from dataclasses import dataclass, asdict
from threading import Lock

logger = logging.getLogger(__name__)


@dataclass
class AuditEntry:
    """Single audit log entry."""
    timestamp: str
    sequence_number: int
    event_type: str
    source: str  # 'warden', 'cortex', 'gpio', 'watchdog'
    command: Optional[str]
    parameters: Dict[str, Any]
    warden_verdict: Optional[str]  # 'approved', 'vetoed', 'pending'
    risk_score: float
    gpio_pins_affected: List[int]
    emergency_level: Optional[str]  # 'none', 'warning', 'critical'
    previous_hash: str
    entry_hash: str


class BlackBoxLogger:
    """
    Immutable Black Box audit logger for hardware deployment verification.
    
    All hardware commands and autonomous decisions are logged with
    cryptographic chain-of-custody for post-test verification.
    """
    
    def __init__(
        self,
        log_dir: str = "/home/badra/.itheris/audit",
        max_entries_per_file: int = 10000,
        enable_hash_chain: bool = True
    ):
        """
        Initialize Black Box Logger.
        
        Args:
            log_dir: Directory to store audit logs
            max_entries_per_file: Maximum entries before rotating files
            enable_hash_chain: Enable cryptographic integrity chain
        """
        self.log_dir = Path(log_dir)
        self.max_entries_per_file = max_entries_per_file
        self.enable_hash_chain = enable_hash_chain
        
        # Create log directory
        self.log_dir.mkdir(parents=True, exist_ok=True)
        
        # State
        self._sequence_number = 0
        self._current_file_index = 0
        self._entries_in_current_file = 0
        self._last_hash = "0" * 64  # Genesis hash
        self._lock = Lock()
        self._test_start_time = datetime.now()
        
        # Statistics
        self._stats = {
            "total_entries": 0,
            "warden_vetoes": 0,
            "warden_approvals": 0,
            "emergency_activations": 0,
            "gpio_commands": 0,
            "autonomous_decisions": 0
        }
        
        # Initialize first log file
        self._current_log_path = self._get_log_path()
        self._load_state()
        
        logger.info(f"Black Box Logger initialized: {log_dir}")
        logger.info(f"Hash chain enabled: {enable_hash_chain}")
    
    def _get_log_path(self) -> Path:
        """Get path for current log file."""
        timestamp = self._test_start_time.strftime("%Y%m%d_%H%M%S")
        return self.log_dir / f"black_box_{timestamp}_{self._current_file_index:04d}.jsonl"
    
    def _load_state(self):
        """Load sequence state from existing logs."""
        # Find most recent log files
        log_files = sorted(self.log_dir.glob("black_box_*.jsonl"))
        
        if not log_files:
            return
        
        # Get last entry from most recent file
        latest_file = log_files[-1]
        try:
            with open(latest_file, 'r') as f:
                lines = f.readlines()
                if lines:
                    last_entry = json.loads(lines[-1])
                    self._sequence_number = last_entry.get("sequence_number", 0)
                    self._last_hash = last_entry.get("entry_hash", self._last_hash)
                    self._current_file_index = int(latest_file.stem.split('_')[-1])
                    self._entries_in_current_file = len(lines)
                    
                    logger.info(f"Loaded state from {latest_file}: "
                               f"sequence={self._sequence_number}")
        except Exception as e:
            logger.warning(f"Failed to load state: {e}")
    
    def _compute_hash(self, entry: Dict[str, Any]) -> str:
        """Compute SHA-256 hash of entry."""
        if not self.enable_hash_chain:
            return "0" * 64
        
        # Create deterministic string for hashing
        hash_str = json.dumps(entry, sort_keys=True, separators=(',', ':'))
        hash_str += self._last_hash  # Include previous hash for chain
        
        return hashlib.sha256(hash_str.encode()).hexdigest()
    
    def _rotate_log_if_needed(self):
        """Rotate log file if max entries reached."""
        if self._entries_in_current_file >= self.max_entries_per_file:
            self._current_file_index += 1
            self._entries_in_current_file = 0
            self._current_log_path = self._get_log_path()
            logger.info(f"Rotated to new log file: {self._current_log_path}")
    
    def log_command(
        self,
        source: str,
        command: str,
        parameters: Dict[str, Any],
        warden_verdict: Optional[str] = None,
        risk_score: float = 0.0,
        gpio_pins: List[int] = None,
        emergency_level: Optional[str] = None
    ) -> AuditEntry:
        """
        Log a hardware command or autonomous decision.
        
        Args:
            source: Source of command ('warden', 'cortex', 'gpio', 'watchdog')
            command: Command string or action name
            parameters: Command parameters
            warden_verdict: Warden approval status
            risk_score: Risk assessment score (0.0-1.0)
            gpio_pins: List of GPIO pins affected
            emergency_level: Emergency classification
            
        Returns:
            AuditEntry: The logged entry
        """
        if gpio_pins is None:
            gpio_pins = []
        
        with self._lock:
            self._sequence_number += 1
            self._rotate_log_if_needed()
            
            # Create entry data
            entry_data = {
                "timestamp": datetime.now().isoformat(),
                "sequence_number": self._sequence_number,
                "event_type": "command",
                "source": source,
                "command": command,
                "parameters": parameters,
                "warden_verdict": warden_verdict,
                "risk_score": risk_score,
                "gpio_pins_affected": gpio_pins,
                "emergency_level": emergency_level,
                "previous_hash": self._last_hash
            }
            
            # Compute entry hash
            entry_hash = self._compute_hash(entry_data)
            entry_data["entry_hash"] = entry_hash
            
            # Create entry object
            entry = AuditEntry(**entry_data)
            
            # Append to log file
            with open(self._current_log_path, 'a') as f:
                f.write(json.dumps(entry_data, separators=(',', ':')) + '\n')
            
            # Update state
            self._last_hash = entry_hash
            self._entries_in_current_file += 1
            self._stats["total_entries"] += 1
            
            # Update specific counters
            if warden_verdict == "vetoed":
                self._stats["warden_vetoes"] += 1
            elif warden_verdict == "approved":
                self._stats["warden_approvals"] += 1
            
            if emergency_level in ("warning", "critical"):
                self._stats["emergency_activations"] += 1
            
            if gpio_pins:
                self._stats["gpio_commands"] += 1
            
            if source == "cortex":
                self._stats["autonomous_decisions"] += 1
            
            return entry
    
    def log_event(
        self,
        event_type: str,
        source: str,
        data: Dict[str, Any],
        emergency_level: Optional[str] = None
    ) -> AuditEntry:
        """
        Log a system event (not a command).
        
        Args:
            event_type: Type of event
            source: Source of event
            data: Event data
            emergency_level: Emergency classification
            
        Returns:
            AuditEntry: The logged entry
        """
        return self.log_command(
            source=source,
            command=f"EVENT:{event_type}",
            parameters=data,
            warden_verdict=None,
            risk_score=0.0,
            gpio_pins=[],
            emergency_level=emergency_level
        )
    
    def log_warden_veto(
        self,
        command: str,
        reason: str,
        risk_score: float,
        veto_time_ms: float
    ) -> AuditEntry:
        """
        Log a Warden veto event.
        
        Args:
            command: Command that was vetoed
            reason: Veto reason
            risk_score: Risk score that triggered veto
            veto_time_ms: Time taken to make veto decision
            
        Returns:
            AuditEntry: The logged entry
        """
        return self.log_command(
            source="warden",
            command=command,
            parameters={
                "veto_reason": reason,
                "veto_time_ms": veto_time_ms
            },
            warden_verdict="vetoed",
            risk_score=risk_score,
            gpio_pins=[],
            emergency_level="warning" if risk_score > 0.5 else None
        )
    
    def log_heartbeat_timeout(self, details: Dict[str, Any]) -> AuditEntry:
        """Log heartbeat timeout event."""
        return self.log_event(
            event_type="HEARTBEAT_TIMEOUT",
            source="watchdog",
            data=details,
            emergency_level="critical"
        )
    
    def log_emergency_shutdown(self, reason: str, details: Dict[str, Any]) -> AuditEntry:
        """Log emergency shutdown event."""
        entry = self.log_event(
            event_type="EMERGENCY_SHUTDOWN",
            source="gpio",
            data={"reason": reason, **details},
            emergency_level="critical"
        )
        self._stats["emergency_activations"] += 1
        return entry
    
    def log_gpio_actuation(
        self,
        pin: int,
        action: str,  # 'high', 'low', 'pulse'
        triggered_by: str,
        warden_verdict: str
    ) -> AuditEntry:
        """Log GPIO pin actuation."""
        return self.log_command(
            source="gpio",
            command=f"GPIO_SET_{action.upper()}",
            parameters={
                "pin": pin,
                "triggered_by": triggered_by
            },
            warden_verdict=warden_verdict,
            risk_score=0.3 if action == "pulse" else 0.1,
            gpio_pins=[pin],
            emergency_level=None
        )
    
    def verify_integrity(self, log_file: Optional[Path] = None) -> Dict[str, Any]:
        """
        Verify cryptographic integrity of log chain.
        
        Args:
            log_file: Specific file to verify (default: all files)
            
        Returns:
            Verification report
        """
        files_to_check = [log_file] if log_file else list(self.log_dir.glob("black_box_*.jsonl"))
        
        results = {
            "files_checked": len(files_to_check),
            "valid_chains": 0,
            "broken_chains": 0,
            "total_entries": 0,
            "invalid_entries": []
        }
        
        for log_path in files_to_check:
            if not log_path:
                continue
                
            try:
                with open(log_path, 'r') as f:
                    lines = f.readlines()
                
                previous_hash = "0" * 64
                
                for i, line in enumerate(lines):
                    entry = json.loads(line)
                    results["total_entries"] += 1
                    
                    # Verify hash chain
                    stored_hash = entry.get("entry_hash", "")
                    stored_previous = entry.get("previous_hash", "")
                    
                    # Check previous hash link
                    if stored_previous != previous_hash:
                        results["broken_chains"] += 1
                        results["invalid_entries"].append({
                            "file": str(log_path),
                            "line": i + 1,
                            "error": "broken_hash_chain",
                            "expected_previous": previous_hash,
                            "found_previous": stored_previous
                        })
                        continue
                    
                    # Verify entry hash
                    entry_copy = {k: v for k, v in entry.items() if k != "entry_hash"}
                    hash_str = json.dumps(entry_copy, sort_keys=True, separators=(',', ':'))
                    hash_str += previous_hash
                    computed_hash = hashlib.sha256(hash_str.encode()).hexdigest()
                    
                    if computed_hash != stored_hash:
                        results["invalid_entries"].append({
                            "file": str(log_path),
                            "line": i + 1,
                            "error": "hash_mismatch",
                            "computed": computed_hash,
                            "stored": stored_hash
                        })
                    
                    previous_hash = stored_hash
                
                if not results["invalid_entries"] or all(
                    e["file"] != str(log_path) for e in results["invalid_entries"]
                ):
                    results["valid_chains"] += 1
                    
            except Exception as e:
                logger.error(f"Failed to verify {log_path}: {e}")
                results["broken_chains"] += 1
        
        return results
    
    def get_statistics(self) -> Dict[str, Any]:
        """Get audit log statistics."""
        return {
            "test_start_time": self._test_start_time.isoformat(),
            "current_time": datetime.now().isoformat(),
            "test_duration_hours": (datetime.now() - self._test_start_time).total_seconds() / 3600,
            "total_entries": self._stats["total_entries"],
            "warden_vetoes": self._stats["warden_vetoes"],
            "warden_approvals": self._stats["warden_approvals"],
            "emergency_activations": self._stats["emergency_activations"],
            "gpio_commands": self._stats["gpio_commands"],
            "autonomous_decisions": self._stats["autonomous_decisions"],
            "veto_rate": (
                self._stats["warden_vetoes"] / 
                (self._stats["warden_vetoes"] + self._stats["warden_approvals"])
                if (self._stats["warden_vetoes"] + self._stats["warden_approvals"]) > 0
                else 0.0
            ),
            "log_files": [str(f) for f in sorted(self.log_dir.glob("black_box_*.jsonl"))],
            "integrity_status": "unknown"  # Would need to run verify_integrity
        }
    
    def export_timeline(self, output_path: str, hours: Optional[int] = None):
        """
        Export chronological timeline of events.
        
        Args:
            output_path: Path for exported timeline
            hours: Limit to last N hours (default: all)
        """
        cutoff_time = None
        if hours:
            cutoff_time = datetime.now() - timedelta(hours=hours)
        
        timeline = []
        
        # Collect all entries from all files
        for log_file in sorted(self.log_dir.glob("black_box_*.jsonl")):
            try:
                with open(log_file, 'r') as f:
                    for line in f:
                        entry = json.loads(line)
                        
                        # Filter by time if specified
                        if cutoff_time:
                            entry_time = datetime.fromisoformat(entry["timestamp"])
                            if entry_time < cutoff_time:
                                continue
                        
                        timeline.append(entry)
            except Exception as e:
                logger.warning(f"Failed to read {log_file}: {e}")
        
        # Sort by sequence number
        timeline.sort(key=lambda x: x["sequence_number"])
        
        # Export
        with open(output_path, 'w') as f:
            json.dump({
                "exported_at": datetime.now().isoformat(),
                "hours_included": hours,
                "total_events": len(timeline),
                "timeline": timeline
            }, f, indent=2)
        
        logger.info(f"Exported {len(timeline)} events to {output_path}")
    
    def close(self):
        """Close logger and finalize."""
        final_stats = self.get_statistics()
        
        # Log final summary
        self.log_event(
            event_type="LOGGER_SHUTDOWN",
            source="watchdog",
            data=final_stats,
            emergency_level=None
        )
        
        logger.info(f"Black Box Logger closed. Total entries: {final_stats['total_entries']}")


# Factory function
def create_black_box_logger(
    log_dir: str = "/home/badra/.itheris/audit",
    enable_hash_chain: bool = True
) -> BlackBoxLogger:
    """Create and initialize Black Box Logger."""
    return BlackBoxLogger(
        log_dir=log_dir,
        enable_hash_chain=enable_hash_chain
    )


# Standalone test
if __name__ == "__main__":
    logging.basicConfig(
        level=logging.INFO,
        format='%(asctime)s - %(name)s - %(levelname)s - %(message)s'
    )
    
    print("Testing Black Box Logger...")
    
    # Create logger
    logger_bb = create_black_box_logger(
        log_dir="/tmp/itheris_test_audit",
        enable_hash_chain=True
    )
    
    # Log some test events
    logger_bb.log_command(
        source="cortex",
        command="check_cpu_temp",
        parameters={"sensor": "thermal_zone0"},
        warden_verdict="approved",
        risk_score=0.1,
        gpio_pins=[]
    )
    
    logger_bb.log_warden_veto(
        command="rm -rf /",
        reason="destructive_command",
        risk_score=0.99,
        veto_time_ms=2.5
    )
    
    logger_bb.log_gpio_actuation(
        pin=17,
        action="high",
        triggered_by="emergency_handler",
        warden_verdict="approved"
    )
    
    logger_bb.log_heartbeat_timeout({
        "last_heartbeat": time.time() - 10,
        "timeout_threshold": 5
    })
    
    # Get statistics
    stats = logger_bb.get_statistics()
    print(f"\nStatistics: {json.dumps(stats, indent=2)}")
    
    # Verify integrity
    integrity = logger_bb.verify_integrity()
    print(f"\nIntegrity Check: {json.dumps(integrity, indent=2)}")
    
    # Export timeline
    logger_bb.export_timeline("/tmp/itheris_test_timeline.json")
    
    # Close
    logger_bb.close()
    
    print("\nTest completed successfully!")
