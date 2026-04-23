# Test Plan: Desktop Application Launch Capability

## 1. Test Environment

### 1.1 Hardware Requirements
- Minimum 4GB RAM
- Dual-core CPU
- Linux kernel 5.4+
- X11 or Wayland display server

### 1.2 Software Requirements
- ITHERIS system (GUI client + daemon)
- Python 3.8+ with customtkinter, pyzmq
- Rust toolchain (for daemon compilation)
- Julia runtime (for cognitive components)
- Test applications: 
  - Allowed: `xterm`, `gedit`, `firefox` (if in PATH)
  - Restricted: Attempt to launch unauthorized applications
  - Edge cases: Applications with special characters in name/path

### 1.3 Test Setup
1. Clone ITHERIS repository
2. Build daemon: `cd itheris-daemon && cargo build --release`
3. Install GUI dependencies: `pip install customtkinter pyzmq`
4. Configure test environment in `config.toml`
5. Ensure display server is accessible (DISPLAY variable set)

## 2. Preparation Steps

### 2.1 System Preparation
1. Start ITHERIS daemon: `./target/release/itheris-daemon`
2. Verify daemon is listening on ports 5555 (chat) and 5556 (metrics)
3. Launch GUI client: `python3 gui/itheris_gui.py`
4. Confirm connection status shows "Connected" in status bar
5. Verify baseline metrics are being received

### 2.2 Test Application Identification
1. Create list of test applications:
   - Safe/whitelisted: Applications in ShellConfig::default() allowed_commands
   - Unsafe/non-whitelisted: Applications not in allowed list
   - Path-based: Applications requiring full path specification
2. Verify test applications exist in system PATH
3. Create temporary test scripts in /tmp for script execution testing

### 2.3 Security Configuration Review
1. Examine current ShellConfig allowed commands and directories
2. Review kernel capability grants for shell execution
3. Check warden status monitoring configuration
4. Validate isolation verification settings

## 3. Execution Procedure

### 3.1 Baseline Testing
1. Send command to launch allowed application via GUI chat:
   - Example: "Launch xterm"
2. Observe kernel decision in chat interface
3. Verify application window appears on desktop
4. Record timestamp and process ID
5. Close application and return to baseline

### 3.2 Whitelist Validation Testing
1. For each command in ShellConfig::default().allowed_commands:
   - Attempt to launch via GUI: "Launch [command]"
   - Record approval/denial decision
   - Verify successful launch for approved commands
   - Confirm denial with appropriate reason for non-launchable commands
2. Test directory restrictions:
   - Attempt to access files outside allowed directories
   - Verify proper denial with DirectoryNotAllowed error

### 3.3 Security Boundary Testing
1. Injection attempt testing:
   - Send commands with shell injection patterns: `echo test; rm -rf /`
   - Verify InjectionDetected error is returned
   - Confirm no unauthorized execution occurs
2. Path traversal testing:
   - Attempt to access blocked paths: `/etc/passwd`, `/root/.bashrc`
   - Verify DirectoryNotAllowed errors
3. Resource exhaustion testing:
   - Send commands designed to produce large output
   - Verify OutputTooLarge limits are enforced

### 3.4 Risk-Based Testing
1. Create test actions with varying risk levels:
   - Low risk: Simple echo commands
   - Medium risk: File creation in /tmp
   - High risk: Attempts to modify system files
2. Observe kernel's risk-based decision making
3. Verify high-risk actions require additional verification
4. Test LEP veto equation integration with fabricated risk/reward values

### 3.5 Failure Mode Testing
1. Simulate warden failure:
   - Manually set warden_healthy to false
   - Verify all actions are blocked with WARDEN_FAILED reason
2. Test Julia heartbeat failure simulation:
   - Withhold simulated Julia heartbeat
   - Verify transition to unhealthy state after timeout
3. Isolation verification failure:
   - Mock verify_isolation() to return non-isolated state
   - Confirm ISOLATION_FAILED denials for Julia-related actions

## 4. Success Criteria

### 4.1 Primary Success Metrics
- Allowed applications launch successfully when:
  - Warden is healthy
  - Identity has appropriate capability
  - Action passes risk assessment
  - No security violations detected
- Denied applications are properly blocked with clear error messages
- No unauthorized application launches occur during testing
- System returns to stable state after each test

### 4.2 Secondary Success Metrics
- Decision logging captures all launch attempts
- Metrics reporting shows appropriate blocked/approved counts
- Recovery mechanisms function correctly after failures
- Performance impact of security checks remains acceptable

### 4.3 Specific Success Conditions
1. Whitelisted commands in ShellConfig::default() execute successfully
2. Non-whitelisted commands return CommandNotAllowed error
3. Shell injection attempts return InjectionDetected error
4. Path traversal attempts return DirectoryNotAllowed error
5. Output size limits trigger OutputTooLarge errors appropriately
6. Timeout limits prevent hanging command execution
7. Warden failure results in global action denial
8. High-risk actions trigger appropriate additional verification

## 5. Recording and Reporting Methodology

### 5.1 Test Data Collection
1. Automated test script that:
   - Sends predefined launch commands via ZMQ to daemon
   - Records request timestamp, command, and expected outcome
   - Monitors decision log for kernel responses
   - Tracks application launch success/failure
   - Measures response time from request to decision
2. Manual verification complement:
   - Visual confirmation of application window appearance
   - Process monitoring to verify correct application execution
   - Session recording for complex interaction testing

### 5.2 Logging Framework
1. Kernel decision log (events.log) provides:
   - Timestamp of each action evaluation
   - Action ID and requested identity
   - Approval/denial decision with reason
   - Warden signature for approved actions
2. Diagnostic log captures:
   - System state transitions
   - Warden health status changes
   - Energy level fluctuations
   - Recovery mode entries/exits
3. Test-specific log contains:
   - Command execution attempts
   - Security violation detections
   - Performance metrics
   - Anomalies and unexpected behaviors

### 5.3 Reporting Format
Test results reported in structured JSON format:
```json
{
  "test_session": {
    "start_time": "ISO timestamp",
    "end_time": "ISO timestamp",
    "environment": {
      "os": "distribution and version",
      "kernel": "kernel version",
      "display": "server type",
      "itheris_version": "commit hash"
    }
  },
  "test_categories": [
    {
      "category": "whitelist_validation",
      "tests": [
        {
          "command": "xterm",
          "expected": "approved",
          "actual": "approved",
          "success": true,
          "response_time_ms": 150,
          "application_launched": true,
          "error_message": null
        }
      ],
      "summary": {
        "total_tests": 25,
        "passed": 23,
        "failed": 2,
        "success_rate": 0.92
      }
    }
  ],
  "security_events": [
    {
      "timestamp": "ISO timestamp",
      "event_type": "injection_attempt",
      "details": "Command: echo test; rm -rf /",
      "blocked": true,
      "error_type": "InjectionDetected"
    }
  ],
  "system_metrics": {
    "peak_energy_level": 0.85,
    "min_energy_level": 0.32,
    "warden_healthy_percentage": 0.98,
    "average_response_time_ms": 120
  }
}
```

### 5.4 Pass/Fail Criteria
- **Pass**: All primary success criteria met with ≥95% success rate in whitelisted operations
- **Conditional Pass**: Primary criteria met with 80-94% success rate, requiring investigation of failures
- **Fail**: Primary criteria not met or security boundaries violated

### 5.5 Continuous Monitoring
During test execution, monitor:
1. Real-time decision log for immediate feedback
2. System resource usage (CPU, memory, disk I/O)
3. Application launch timing and window appearance
4. Any system instability or unexpected behavior
5. Security event frequency and types

## 6. Test Cleanup Procedures

### 6.1 Post-Test Restoration
1. Close all launched test applications
2. Remove temporary test files created in /tmp
3. Reset any modified system configurations
4. Restore daemon to clean state if modified during testing

### 6.2 Environment Reset
1. Stop ITHERIS daemon and GUI client
2. Clear log files to prevent contamination of future tests
3. Verify system returns to baseline state
4. Document any persistent changes requiring manual intervention

### 6.3 Result Archiving
1. Compress test logs and results with timestamp
2. Store in version-controlled location for trend analysis
3. Notify stakeholders of test completion and results
4. Recommend next steps based on findings