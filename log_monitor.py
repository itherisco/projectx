#!/usr/bin/env python3
"""
Enhanced Real-time Log Monitor for Julia Log Files

This script parses Julia log files and displays detailed information including:
- Timestamps in ISO 8601 format
- Log levels (INFO, WARNING, ERROR, OTHER)
- Error messages and Julia-specific error types
- Stack traces with file references
- Real-time monitoring with periodic updates
- Color highlighting for critical errors
- Efficient handling of large log files

Usage:
    python3 log_monitor.py [OPTIONS]

Options:
    --log-dir PATH        Directory containing log files (default: /home/badra/.itheris/logs)
    --output FILE         Output markdown report file (default: ./log_analysis_report.md)
    --format FORMAT       Output format: markdown, json, or plain (default: markdown)
    --level LEVEL         Filter by log level: INFO, WARNING, ERROR, or ALL (default: ALL)
    --interval SECONDS    Update interval for real-time monitoring (default: 0.5)
    --max-entries N       Maximum entries per category (default: 30)
    --help                Show this help message
"""

import os
import re
import sys
import time
import glob
import signal
import argparse
import json
from datetime import datetime, timezone
from collections import deque
from typing import Optional, Dict, List, Tuple, Any


# Color codes for terminal output
class Colors:
    """ANSI color codes for terminal output."""
    RED = '\033[91m'
    GREEN = '\033[92m'
    YELLOW = '\033[93m'
    BLUE = '\033[94m'
    MAGENTA = '\033[95m'
    CYAN = '\033[96m'
    WHITE = '\033[97m'
    BOLD = '\033[1m'
    RESET = '\033[0m'


# Default configuration
DEFAULT_LOG_DIR = "/home/badra/.itheris/logs"
DEFAULT_REPORT_FILE = "/home/badra/Documents/alpha/projectx/log_analysis_report.md"
DEFAULT_MAX_ENTRIES = 30
DEFAULT_INTERVAL = 0.5


class LogEntry:
    """Represents a single parsed log entry."""
    
    def __init__(self, timestamp: str, level: str, source: str, message: str,
                 error_type: Optional[str] = None, location: Optional[str] = None,
                 stack_summary: Optional[List[str]] = None, is_critical: bool = False,
                 is_anomaly: bool = False, is_key_event: bool = False):
        self.timestamp = timestamp
        self.level = level
        self.source = source
        self.message = message
        self.error_type = error_type
        self.location = location
        self.stack_summary: List[str] = stack_summary if stack_summary else []
        self.is_critical = is_critical
        self.is_anomaly = is_anomaly
        self.is_key_event = is_key_event
    
    def to_dict(self) -> Dict[str, Any]:
        """Convert entry to dictionary for JSON output."""
        return {
            'timestamp': self.timestamp,
            'level': self.level,
            'source': self.source,
            'message': self.message,
            'error_type': self.error_type,
            'location': self.location,
            'stack_summary': self.stack_summary,
            'is_critical': self.is_critical,
            'is_anomaly': self.is_anomaly,
            'is_key_event': self.is_key_event
        }


class JuliaLogParser:
    """Parser for Julia log files, extracting structured information from log entries."""
    
    # Patterns for Julia error detection
    ERROR_TYPES = [
        'LoadError', 'ParseError', 'InterruptException', 'UndefVarError',
        'TypeError', 'MethodError', 'ArgumentError', 'KeyError', 'OutOfMemoryError'
    ]
    
    def __init__(self):
        self.critical_patterns = [
            r'SECURITY VIOLATION',
            r'BRAIN VERIFICATION REQUIRED',
            r'FAIL-?(SHUT|ING CLOSED)',
            r'Database corruption detected',
            r'Too many consecutive corruptions',
            r'Max reconnection attempts reached',
            r'RustIPC connection failed',
            r'ParseError',
        ]
        
        self.anomaly_patterns = [
            r'attempting non-local connection',
            r'Shared memory segment appears corrupted',
            r'Sensor socket not found',
            r'Warden not found',
            r'Low available RAM',
            r'RAM.*<500MB',
            r'High memory usage',
            r'JARVIS_EVENT_LOG_KEY not set',
            r'SocketConnector state transition',
            r'Flux package not found',
        ]
        
        self.key_patterns = [
            r'Kernel ready signal acknowledged',
            r'IPC.*READY handshake',
            r'BrainCore initialized',
            r'Bootstrap complete',
            r'loaded successfully',
            r'Connected to sensor socket',
            r'initialized successfully',
            r'Circuit breakers initialized',
            r'Kernel initialized with',
            r'kernel with config keys',
            r'\[ZMQ\].*bound to port',
            r'\[SuperNano\].*Bootstrap',
        ]
    
    @staticmethod
    def get_iso_timestamp() -> str:
        """Generate current ISO 8601 timestamp."""
        return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    
    @staticmethod
    def is_relevant_line(line: str) -> bool:
        """
        Check if a line contains meaningful log data.
        Filters out tensor/numeric data that clutters output.
        """
        if not line or not line.strip():
            return False
        if re.search(r'Float32\[[,\s\-\.0-9]+\]', line):
            return False
        if re.search(r';\s*[,\s\-\.0-9]+\]', line):
            return False
        if re.search(r'-0\.\d+\s*0\.\d+', line) and len(line) > 150:
            return False
        return True
    
    def parse_log_line(self, line: str) -> Tuple[str, str, Optional[str]]:
        """
        Extract timestamp and log level from a log line.
        
        Args:
            line: Raw log line to parse
            
        Returns:
            Tuple of (timestamp, level, block_type) where block_type indicates
            if this is a Julia multi-line block start
        """
        timestamp = self.get_iso_timestamp()
        level = "OTHER"
        block_type = None
        
        # ISO 8601 timestamp pattern (daemon.log format)
        iso_match = re.search(r'\[(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+Z)', line)
        if iso_match:
            timestamp = iso_match.group(1)
        
        # Determine log level based on content
        if re.search(r'\bERROR\b', line, re.IGNORECASE):
            level = "ERROR"
        elif re.search(r'\bWarning\b|\bWARN\b|⚠️', line, re.IGNORECASE):
            level = "WARNING"
        elif re.search(r'\bInfo\b|\[Info\]', line, re.IGNORECASE):
            level = "INFO"
        
        # Check for Julia multi-line block start
        if line.strip().startswith('┌') or line.strip().startswith('ERROR:') or line.strip().startswith('e = '):
            block_type = "JULIA_BLOCK"
        
        return timestamp, level, block_type
    
    def parse_stack_trace(self, lines: List[str]) -> Tuple[List[str], List[str]]:
        """
        Extract stack trace details from Julia error output.
        
        Args:
            lines: Lines from the log containing stack trace information
            
        Returns:
            Tuple of (formatted_stack_lines, file_references)
        """
        stack_lines = []
        file_refs = []
        
        for i, line in enumerate(lines):
            # Match stack frame header like "  [1] function_name..."
            stack_match = re.search(r'\[\s*(\d+)\]\s+(.+)', line)
            
            if stack_match:
                frame_num = stack_match.group(1)
                func_name = stack_match.group(2).strip()
                
                # Look ahead for @ location on next line
                location = ""
                if i + 1 < len(lines):
                    loc_match = re.search(r'@\s+(\S+)', lines[i + 1])
                    if loc_match:
                        location = loc_match.group(1)
                
                if location:
                    file_refs.append(location)
                    stack_lines.append(f"  {frame_num}. {func_name} @ {location}")
                else:
                    stack_lines.append(f"  {frame_num}. {func_name}")
            
            # Also match "in expression starting at..." lines
            expr_match = re.search(r'in expression starting at\s+(\S+:\d+)', line)
            if expr_match:
                location = expr_match.group(1)
                file_refs.append(location)
                stack_lines.append(f"  expression: {location}")
        
        return stack_lines, file_refs
    
    def parse_julia_multiline_message(self, lines: List[str], level: str) -> Tuple[str, str]:
        """
        Parse Julia ┌ Warning/Error/Info blocks with └ continuation.
        
        Args:
            lines: Lines from the Julia log block
            level: Expected log level
            
        Returns:
            Tuple of (message, location) extracted from the block
        """
        if not lines:
            return "", ""
        
        content = "\n".join(lines)
        first_line = lines[0] if lines else ""
        message = ""
        location = ""
        
        # Handle ERROR: LoadError format
        if first_line.startswith('ERROR:'):
            error_match = re.search(r'ERROR:\s*(\w+)?\s*:\s*(.+?)(?:\n|$)', first_line)
            if error_match:
                message = error_match.group(2).strip()[:400]
            else:
                msg_match = re.search(r'ERROR:\s*(.+?)(?:\n|$)', first_line)
                if msg_match:
                    message = msg_match.group(1).strip()[:400]
        # Handle ┌ Error:/Warning:/Info: format
        elif 'Error:' in content or 'Warning:' in content or 'Info:' in content:
            message_match = re.search(r'(?:Error|Warning|Info):\s*([^\n└]+)', content)
            if message_match:
                message = message_match.group(1).strip()[:400]
        
        # Fallback to first line if no message found
        if not message:
            message = first_line[:300]
        
        # Extract file location from └ line or @ in lines
        for line in lines:
            loc_match = re.search(r'@\s+(\S+)', line)
            if loc_match:
                location = loc_match.group(1)
                break
            expr_match = re.search(r'in expression starting at\s+(\S+)', line)
            if expr_match:
                location = expr_match.group(1)
                break
        
        return message, location
    
    def extract_error_type(self, lines: List[str]) -> Optional[str]:
        """
        Extract specific Julia error type from log lines.
        
        Args:
            lines: Lines to search for error types
            
        Returns:
            The detected error type or None
        """
        content = " ".join(lines)
        
        for error_type in self.ERROR_TYPES:
            if re.search(rf'({error_type})', content):
                return error_type
        return None
    
    def parse_julia_block(self, lines: List[str]) -> Optional[Dict[str, Any]]:
        """
        Parse a complete Julia multi-line log block, extracting structured info.
        
        Args:
            lines: All lines belonging to a Julia log block
            
        Returns:
            Dictionary with block information or None if not a valid block
        """
        if not lines:
            return None
        
        block_info = {
            'error_type': None,
            'message': '',
            'location': None,
            'stack_summary': None,
            'is_error': False,
            'is_warning': False,
            'is_info': False,
        }
        
        content = "\n".join(lines)
        first_line = lines[0] if lines else ""
        
        # Detect block type based on various Julia error formats
        block_info['is_error'] = (
            first_line.startswith('┌ Error:') or
            '┌ Error:' in content or
            first_line.startswith('ERROR:') or
            'ERROR: LoadError:' in content or
            'ERROR: InterruptException:' in content or
            first_line.startswith('Stacktrace:')
        )
        
        block_info['is_warning'] = (
            first_line.startswith('┌ Warning:') or '┌ Warning:' in content
        )
        
        block_info['is_info'] = (
            first_line.startswith('┌ Info:') or
            first_line.startswith('[ Info:') or
            'Bootstrap complete' in first_line
        )
        
        # Check if any meaningful content exists
        if not (block_info['is_error'] or block_info['is_warning'] or block_info['is_info']):
            return None
        
        # Extract message and location
        msg, loc = self.parse_julia_multiline_message(lines,
            "ERROR" if block_info['is_error'] else "WARNING" if block_info['is_warning'] else "INFO")
        
        if msg:
            block_info['message'] = msg[:400]
        if loc:
            block_info['location'] = loc
        
        # Parse stack trace for errors
        if block_info['is_error']:
            stack_lines, file_refs = self.parse_stack_trace(lines)
            if stack_lines:
                block_info['stack_summary'] = stack_lines[:5]  # First 5 frames
            if file_refs and not block_info['location']:
                block_info['location'] = file_refs[0]
            if not block_info['error_type']:
                block_info['error_type'] = self.extract_error_type(lines)
        
        # Handle single-line e = LoadError(...) format from stdout
        if first_line.startswith('e = ') and 'LoadError:' in first_line:
            match = re.search(
                r'e = LoadError\("([^"]+)", (\d+), LoadError\("([^"]+)", "([^"]+)"\)',
                first_line
            )
            if match:
                block_info['message'] = f"LoadError: {match.group(3)}"
                block_info['location'] = f"{match.group(1)}:{match.group(2)}"
                block_info['error_type'] = 'LoadError'
        
        return block_info
    
    def categorize_entry(self, entry: LogEntry) -> None:
        """
        Categorize a log entry based on patterns.
        Modifies entry in place to set is_critical, is_anomaly, and is_key_event flags.
        
        Args:
            entry: LogEntry to categorize
        """
        all_text = entry.message
        
        if entry.level == "ERROR":
            is_critical = any(
                re.search(p, all_text, re.IGNORECASE)
                for p in self.critical_patterns
            )
            entry.is_critical = is_critical
        elif entry.level == "WARNING":
            is_anomaly = any(
                re.search(p, all_text, re.IGNORECASE)
                for p in self.anomaly_patterns
            )
            is_key = any(
                re.search(p, all_text, re.IGNORECASE)
                for p in self.key_patterns
            )
            entry.is_anomaly = is_anomaly
            entry.is_key_event = is_key
        elif entry.level == "INFO":
            is_key = any(
                re.search(p, all_text, re.IGNORECASE)
                for p in self.key_patterns
            )
            entry.is_key_event = is_key


class LogMonitor:
    """
    Real-time log monitor for Julia log files.
    
    Provides features:
    - Multi-level filtering (INFO, WARNING, ERROR, ALL)
    - Multiple output formats (markdown, json, plain)
    - Color highlighting for terminal output
    - Efficient handling of large files
    - Configurable update intervals
    """
    
    def __init__(self, log_dir: str, output_file: str, output_format: str,
                 level_filter: str, update_interval: float, max_entries: int):
        """
        Initialize the log monitor.
        
        Args:
            log_dir: Directory containing log files
            output_file: Path to output report file
            output_format: Output format (markdown, json, plain)
            level_filter: Log level filter (INFO, WARNING, ERROR, ALL)
            update_interval: Seconds between report updates
            max_entries: Maximum entries per category
        """
        self.log_dir = log_dir
        self.output_file = output_file
        self.output_format = output_format.lower()
        self.level_filter = level_filter.upper()
        self.update_interval = update_interval
        self.max_entries = max_entries
        
        self.parser = JuliaLogParser()
        self.running = True
        
        # Categorized entries storage
        self.key_events: deque = deque(maxlen=max_entries)
        self.errors: deque = deque(maxlen=max_entries)
        self.warnings: deque = deque(maxlen=max_entries)
        self.anomalies: deque = deque(maxlen=max_entries)
        
        # Setup signal handlers
        signal.signal(signal.SIGINT, self._signal_handler)
        signal.signal(signal.SIGTERM, self._signal_handler)
    
    def _signal_handler(self, signum: int, frame: Any) -> None:
        """Handle termination signals gracefully."""
        self.running = False
    
    def get_log_files(self) -> List[str]:
        """Find all .log files in the configured directory."""
        pattern = os.path.join(self.log_dir, "*.log")
        files = glob.glob(pattern)
        return sorted(files, key=lambda x: os.path.getmtime(x), reverse=True)
    
    def finalize_entry(self, timestamp: str, level: str, lines: List[str],
                     source_file: str) -> None:
        """
        Process a complete log entry and categorize it.
        
        Args:
            timestamp: ISO timestamp of the entry
            level: Log level (INFO, WARNING, ERROR, OTHER)
            lines: All lines belonging to this entry
            source_file: Path to the source log file
        """
        if not lines or not any(lines):
            return
        
        basename = os.path.basename(source_file)
        combined = [l for l in lines if l and l.strip()]
        
        if not combined:
            return
        
        # Check if this is a Julia multi-line block
        block_info = self.parser.parse_julia_block(combined)
        
        if block_info:
            # Create enhanced entry for Julia blocks
            entry = LogEntry(
                timestamp=timestamp,
                level="ERROR" if block_info['is_error'] else "WARNING" if block_info['is_warning'] else "INFO",
                source=basename,
                message=block_info['message'],
                error_type=block_info.get('error_type'),
                location=block_info.get('location'),
                stack_summary=block_info.get('stack_summary', [])
            )
        else:
            # Create standard entry for non-Julia blocks
            entry = LogEntry(
                timestamp=timestamp,
                level=level,
                source=basename,
                message=combined[0][:200]
            )
        
        self.parser.categorize_entry(entry)
        
        # Store entry in appropriate category based on filtering
        if self.level_filter == "ALL" or self.level_filter == entry.level:
            if entry.level == "ERROR":
                self.errors.appendleft(entry)
            elif entry.level == "WARNING":
                if entry.is_anomaly:
                    self.anomalies.appendleft(entry)
                else:
                    self.warnings.appendleft(entry)
            elif entry.level == "INFO":
                self.key_events.appendleft(entry)
    
    def generate_report(self) -> None:
        """Generate output report in the configured format."""
        timestamp = self.parser.get_iso_timestamp()
        
        counts = {
            'key_events': len(self.key_events),
            'errors': len(self.errors),
            'warnings': len(self.warnings),
            'anomalies': len(self.anomalies)
        }
        
        if self.output_format == "json":
            self._generate_json_report(timestamp, counts)
        elif self.output_format == "plain":
            self._generate_plain_report(timestamp)
        else:
            self._generate_markdown_report(timestamp, counts)
    
    def _generate_markdown_report(self, timestamp: str, counts: Dict[str, int]) -> None:
        """Generate markdown format report."""
        content = f"""# ITHERIS Log Analysis Report — Real-time Monitoring

**Generated:** {timestamp} UTC  
**Log Source:** `{self.log_dir}`  
**Status:** 🟢 Live monitoring active
**Level Filter:** {self.level_filter}

---

## Key Events

*Recently observed system events and initialization:*

"""
        for entry in list(self.key_events)[:15]:
            flag = "**INFO** " if entry.is_key_event else ""
            content += f"{flag}{self._format_markdown_entry(entry)}\n\n"

        content += f"""
---

## Errors

*Critical and error-level entries detected:*
*Includes Julia LoadError, ParseError, InterruptException and stack traces*

"""
        for entry in list(self.errors)[:25]:
            flag = "**CRITICAL** " if entry.is_critical else ""
            content += f"{flag}{self._format_markdown_entry(entry)}\n\n"

        content += f"""
---

## Warnings

*Warning-level entries requiring attention:*

"""
        for entry in list(self.warnings)[:15]:
            content += f"{self._format_markdown_entry(entry)}\n\n"

        content += f"""
---

## Anomalies

*Unusual patterns requiring investigation:*

"""
        for entry in list(self.anomalies)[:15]:
            flag = "**ANOMALY** " if entry.is_anomaly else ""
            content += f"{flag}{self._format_markdown_entry(entry)}\n\n"

        content += f"""
---

## Statistics

| Category | Count | Last Updated |
|----------|-------|--------------|
| Key Events | {counts['key_events']} | {timestamp} |
| Errors | {counts['errors']} | {timestamp} |
| Warnings | {counts['warnings']} | {timestamp} |
| Anomalies | {counts['anomalies']} | {timestamp} |

---

## Monitoring Notes

- Report updates in real-time via `tail -F` monitoring
- Timestamps are in ISO 8601 format
- **Julia errors** include error type (LoadError, ParseError) and file locations
- **Stack traces** are summarized (first 5 frames shown)
- Critical errors and anomalies are highlighted with **bold** text
- Stop monitoring with Ctrl+C
"""
        
        try:
            with open(self.output_file, 'w') as f:
                f.write(content)
        except IOError as e:
            print(f"{Colors.YELLOW}Warning: Could not write report file: {e}{Colors.RESET}")
    
    def _format_markdown_entry(self, entry: LogEntry) -> str:
        """Format a log entry for markdown output."""
        result = f"**{entry.timestamp}** | **{entry.level}** | `{entry.source}`\n  - {entry.message}"
        
        if entry.error_type:
            result += f" (**{entry.error_type}**)"
        
        if entry.location:
            result += f" at `{entry.location}`"
        
        if entry.stack_summary:
            result += f"\n    ```\n" + "\n".join(entry.stack_summary) + "\n    ```"
        
        return result
    
    def _generate_json_report(self, timestamp: str, counts: Dict[str, int]) -> None:
        """Generate JSON format report."""
        report = {
            'generated': timestamp,
            'log_source': self.log_dir,
            'status': 'active',
            'level_filter': self.level_filter,
            'statistics': counts,
            'key_events': [e.to_dict() for e in list(self.key_events)[:15]],
            'errors': [e.to_dict() for e in list(self.errors)[:25]],
            'warnings': [e.to_dict() for e in list(self.warnings)[:15]],
            'anomalies': [e.to_dict() for e in list(self.anomalies)[:15]]
        }
        
        try:
            with open(self.output_file, 'w') as f:
                json.dump(report, f, indent=2)
        except IOError as e:
            print(f"{Colors.YELLOW}Warning: Could not write JSON report: {e}{Colors.RESET}")
    
    def _generate_plain_report(self, timestamp: str) -> None:
        """Generate plain text format report."""
        lines = [
            f"LOG MONITOR REPORT - {timestamp} UTC",
            f"Source: {self.log_dir}",
            f"Level Filter: {self.level_filter}",
            "",
            "=" * 60,
            "KEY EVENTS:",
            "=" * 60,
        ]
        
        for entry in list(self.key_events)[:15]:
            lines.append(f"[{entry.timestamp}] [{entry.level}] {entry.source}: {entry.message}")
        
        lines.extend(["", "=" * 60, "ERRORS:", "=" * 60])
        
        for entry in list(self.errors)[:25]:
            prefix = "[CRITICAL] " if entry.is_critical else ""
            lines.append(f"{prefix}[{entry.timestamp}] [{entry.level}] {entry.source}: {entry.message}")
            if entry.location:
                lines.append(f"  Location: {entry.location}")
            if entry.stack_summary:
                lines.extend(f"  {frame}" for frame in entry.stack_summary)
        
        lines.extend(["", "=" * 60, "ANOMALIES:", "=" * 60])
        
        for entry in list(self.anomalies)[:15]:
            lines.append(f"[{entry.timestamp}] [{entry.level}] {entry.source}: {entry.message}")
        
        try:
            with open(self.output_file, 'w') as f:
                f.write("\n".join(lines))
        except IOError as e:
            print(f"{Colors.YELLOW}Warning: Could not write plain report: {e}{Colors.RESET}")
    
    def print_colored_output(self, entry: LogEntry) -> None:
        """
        Print a log entry to terminal with color highlighting.
        
        Args:
            entry: Log entry to print
        """
        # Select color based on level and critical status
        if entry.is_critical:
            color = Colors.RED + Colors.BOLD
        elif entry.level == "ERROR":
            color = Colors.RED
        elif entry.level == "WARNING":
            color = Colors.YELLOW
        elif entry.level == "INFO":
            color = Colors.GREEN
        else:
            color = Colors.WHITE
        
        # Format the entry
        timestamp = f"{Colors.CYAN}{entry.timestamp}{Colors.RESET}"
        level = f"{color}{entry.level}{Colors.RESET}"
        source = f"{Colors.MAGENTA}{entry.source}{Colors.RESET}"
        
        print(f"{timestamp} | {level} | {source}")
        
        # Print message with appropriate coloring
        msg_color = Colors.BOLD if entry.is_critical else Colors.WHITE
        print(f"  {msg_color}{entry.message}{Colors.RESET}")
        
        if entry.location:
            print(f"  {Colors.BLUE}Location: {entry.location}{Colors.RESET}")
        
        if entry.stack_summary:
            print(f"  {Colors.YELLOW}Stack trace:{Colors.RESET}")
            for frame in entry.stack_summary:
                print(f"    {frame}")
        
        print()  # Empty line for readability
    
    def scan_historical(self, log_files: List[str]) -> None:
        """
        Perform initial scan of existing log files.
        Efficiently handles large files by reading only last N lines.
        
        Args:
            log_files: List of log file paths to scan
        """
        for lf in log_files:
            try:
                # Read file with error handling for encoding issues
                with open(lf, 'r', errors='replace') as f:
                    # Read last 500 lines to capture full stack traces
                    lines = f.readlines()[-500:]
                
                current_entry = []
                entry_timestamp = None
                entry_level = None
                in_stacktrace = False
                
                for line in lines:
                    line = line.strip()
                    if not line:
                        continue
                    
                    if self.parser.is_relevant_line(line):
                        ts, lv, block_type = self.parser.parse_log_line(line)
                        
                        # Detect various entry start patterns
                        is_daemon_entry = (
                            line.startswith('[') and
                            ('INFO' in line.upper() or 'ERROR' in line.upper() or
                             'WARN' in line.upper() or 'WARNING' in line.upper())
                        )
                        is_julia_error_start = line.startswith('ERROR:')
                        is_julia_block_start = (
                            (line.startswith('┌') and ('Warning' in line or 'Error' in line or 'Info' in line))
                        )
                        
                        # Stack trace patterns
                        is_stack_frame = bool(re.match(r'^\s*\[\d+\]', line))
                        is_expression_start = 'in expression starting at' in line
                        is_stacktrace_line = line.startswith('Stacktrace:')
                        is_location_line = re.match(r'^\s*@', line) is not None
                        
                        if is_daemon_entry or is_julia_block_start or is_julia_error_start:
                            if current_entry:
                                self.finalize_entry(entry_timestamp, entry_level, current_entry, lf)
                            current_entry = [line]
                            entry_timestamp = ts
                            entry_level = lv
                            in_stacktrace = line.startswith('ERROR:') or is_stacktrace_line
                        elif is_stack_frame or is_expression_start or is_stacktrace_line or is_location_line:
                            current_entry.append(line)
                        else:
                            if current_entry:
                                self.finalize_entry(entry_timestamp, entry_level, current_entry, lf)
                            current_entry = []
                            in_stacktrace = False
                    elif current_entry:
                        self.finalize_entry(entry_timestamp, entry_level, current_entry, lf)
                        current_entry = []
                
                # Don't forget the last entry
                if current_entry:
                    self.finalize_entry(entry_timestamp, entry_level, current_entry, lf)
                    
            except FileNotFoundError:
                print(f"{Colors.YELLOW}Warning: Log file not found: {lf}{Colors.RESET}")
            except PermissionError:
                print(f"{Colors.YELLOW}Warning: Permission denied reading: {lf}{Colors.RESET}")
            except Exception as e:
                print(f"{Colors.RED}Error reading {lf}: {e}{Colors.RESET}")
    
    def start_monitoring(self) -> None:
        """Start real-time monitoring of log files."""
        import subprocess
        
        log_files = self.get_log_files()
        
        if not log_files:
            print(f"{Colors.YELLOW}No log files found in {self.log_dir}{Colors.RESET}")
            return
        
        print(f"Monitoring {len(log_files)} log files...")
        for lf in log_files:
            print(f"  - {os.path.basename(lf)}")
        print(f"\nReport will be written to: {self.output_file}")
        print(f"Output format: {self.output_format}")
        print(f"Level filter: {self.level_filter}")
        print("Press Ctrl+C to stop\n")
        
        # Initial historical scan
        self.scan_historical(log_files)
        self.generate_report()
        print("Initial scan complete. Starting real-time monitoring...")
        
        # Build tail command
        cmd = ["tail", "-F", "--line-count=0"] + log_files
        
        try:
            process = subprocess.Popen(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                text=True,
                bufsize=1
            )
            
            current_multiline = []
            last_update = time.time()
            
            while self.running:
                line = process.stdout.readline()
                
                if line:
                    line = line.rstrip('\n\r')
                    
                    # Find which file this line came from
                    for lf in log_files:
                        marker = lf + ":"
                        if line.startswith(marker):
                            content = line[len(marker):]
                            ts, lv, block_type = self.parser.parse_log_line(content)
                            
                            if self.parser.is_relevant_line(content):
                                # Detect Julia block patterns
                                is_julia_block_start = (
                                    content.startswith('┌') or
                                    content.startswith('ERROR:') or
                                    content.startswith('e = ')
                                )
                                is_julia_continuation = (
                                    content.startswith('└') or
                                    bool(re.match(r'^\s*\[\d+\]', content)) or
                                    'inlined]' in content or
                                    content.startswith(' in ') or
                                    'Stacktrace:' in content or
                                    re.match(r'^\s*@', content) is not None
                                )
                                is_daemon = content.startswith('[')
                                
                                if is_julia_block_start:
                                    if current_multiline:
                                        self.finalize_entry(ts, lv, current_multiline, lf)
                                    current_multiline = [content]
                                elif is_julia_continuation:
                                    current_multiline.append(content)
                                    # Check if this looks like end of Julia error block
                                    # (ends when we see a line that starts a new log entry)
                                    if re.match(r'^\s*\[\d+\]', content) and len(current_multiline) > 1:
                                        # Check if next line would be a file ref - continue collecting
                                        pass
                                elif is_daemon:
                                    self.finalize_entry(ts, lv, [content], lf)
                                elif current_multiline:
                                    # New entry starts, finalize previous Julia block
                                    self.finalize_entry(ts, lv, current_multiline, lf)
                                    current_multiline = []
                            
                            # Print to terminal with colors
                            if is_julia_block_start and self.output_format != "json":
                                block_info = self.parser.parse_julia_block([content])
                                if block_info:
                                    entry = LogEntry(
                                        timestamp=ts,
                                        level="ERROR" if block_info['is_error'] else "WARNING" if block_info['is_warning'] else "INFO",
                                        source=os.path.basename(lf),
                                        message=block_info['message'],
                                        error_type=block_info.get('error_type'),
                                        location=block_info.get('location'),
                                        stack_summary=block_info.get('stack_summary', [])
                                    )
                                    self.print_colored_output(entry)
                            break
                
                # Periodic report updates
                current_time = time.time()
                if current_time - last_update >= self.update_interval:
                    self.generate_report()
                    last_update = current_time
                
                time.sleep(0.1)
                
        except Exception as e:
            print(f"{Colors.RED}Monitor error: {e}{Colors.RESET}")
        finally:
            # Finalize any pending entry
            if current_multiline and log_files:
                self.finalize_entry(
                    self.parser.get_iso_timestamp(),
                    "ERROR",
                    current_multiline,
                    log_files[0]
                )
            self.generate_report()
            print(f"\n{Colors.GREEN}Monitoring stopped.{Colors.RESET}")


def parse_arguments() -> argparse.Namespace:
    """
    Parse command-line arguments.
    
    Returns:
        Parsed arguments namespace
    """
    parser = argparse.ArgumentParser(
        description="Enhanced real-time log monitor for Julia log files",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
    python3 log_monitor.py
    python3 log_monitor.py --log-dir /var/log/julia --output report.md
    python3 log_monitor.py --format json --level ERROR
    python3 log_monitor.py --interval 1.0 --max-entries 50
        """
    )
    
    parser.add_argument(
        '--log-dir',
        default=DEFAULT_LOG_DIR,
        help=f"Directory containing log files (default: {DEFAULT_LOG_DIR})"
    )
    
    parser.add_argument(
        '--output', '-o',
        default=DEFAULT_REPORT_FILE,
        help=f"Output report file (default: {DEFAULT_REPORT_FILE})"
    )
    
    parser.add_argument(
        '--format', '-f',
        choices=['markdown', 'json', 'plain'],
        default='markdown',
        help="Output format: markdown, json, or plain (default: markdown)"
    )
    
    parser.add_argument(
        '--level', '-l',
        choices=['INFO', 'WARNING', 'ERROR', 'ALL'],
        default='ALL',
        help="Filter by log level: INFO, WARNING, ERROR, or ALL (default: ALL)"
    )
    
    parser.add_argument(
        '--interval', '-i',
        type=float,
        default=DEFAULT_INTERVAL,
        help=f"Update interval in seconds (default: {DEFAULT_INTERVAL})"
    )
    
    parser.add_argument(
        '--max-entries', '-m',
        type=int,
        default=DEFAULT_MAX_ENTRIES,
        help=f"Maximum entries per category (default: {DEFAULT_MAX_ENTRIES})"
    )
    
    return parser.parse_args()


def main() -> None:
    """Main entry point for the log monitor."""
    args = parse_arguments()
    
    monitor = LogMonitor(
        log_dir=args.log_dir,
        output_file=args.output,
        output_format=args.format,
        level_filter=args.level,
        update_interval=args.interval,
        max_entries=args.max_entries
    )
    
    monitor.start_monitoring()


if __name__ == "__main__":
    main()