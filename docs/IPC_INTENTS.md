# ITHERIS IPC Intents Documentation

## Overview

This document describes the valid IPC intent/target combinations for the ITHERIS system's IPC communication protocol.

## Valid Intents

### System Intents

#### `heartbeat`
- **Target:** `warden`
- **Description:** Health check heartbeat
- **Purpose:** Verify daemon health and status
- **Response:** Returns warden status and health information
- **Example:**
  ```json
  {"intent":"heartbeat","target":"warden"}
  ```

### Action Intents

#### `execute` / `execute_capability`
- **Target:** `warden`
- **ActionType:** Execute
- **Description:** Execute a command or capability
- **Risk Level:** Critical
- **Example:**
  ```json
  {"intent":"execute","target":"warden","params":{"action":"echo","args":["test"]}}
  ```

#### `write_file` / `write`
- **Target:** `warden`
- **ActionType:** WriteFile
- **Description:** Write to a file
- **Risk Level:** High
- **Example:**
  ```json
  {"intent":"write_file","target":"warden","params":{"path":"/tmp/test.txt","content":"test"}}
  ```

#### `read_file` / `read`
- **Target:** `warden`
- **ActionType:** ReadFile
- **Description:** Read from a file
- **Risk Level:** Low
- **Example:**
  ```json
  {"intent":"read_file","target":"warden","params":{"path":"/tmp/test.txt"}}
  ```

#### `network_request` / `http` / `fetch_data`
- **Target:** `warden`
- **ActionType:** NetworkRequest
- **Description:** Make a network request
- **Risk Level:** High
- **Example:**
  ```json
  {"intent":"network_request","target":"warden","params":{"url":"https://example.com"}}
  ```

## Valid Targets

### `warden`
- The primary target for most IPC requests
- Handles action approval, execution, and security enforcement
- All action intents should target `warden`

## Invalid/Unsupported Intent/Target Combinations

The following combinations are currently **not supported** and will return a veto response:

- `status`/`daemon` - Not implemented
- `chat`/`brain` - Not implemented (chat functionality may be handled differently)
- `approve`/`warden` - Approval should be done via HTTP API, not IPC

## IPC Message Format

### Request Format
```json
{
  "intent": "<intent>",
  "target": "<target>",
  "params": {
    // Optional parameters specific to the intent
  }
}
```

### Response Format
```json
{
  "status": "sanctioned|vetoed",
  "result": {
    // Result data if sanctioned
  },
  "error": "<error message if vetoed>",
  "execution_id": "<uuid>",
  "timestamp": "<iso8601 timestamp>",
  "confidence": 0.9,
  "fallback_used": false,
  "fallback_reason": null,
  "sources": []
}
```

## Usage Examples

### Heartbeat
```bash
echo '{"intent":"heartbeat","target":"warden"}' | socat - UNIX-CONNECT:/home/badra/.itheris/run/itheris.sock
```

### Execute Command (requires flow_token for high-risk actions)
```bash
echo '{"intent":"execute","target":"warden","params":{"action":"echo","args":["test"]}}' | socat - UNIX-CONNECT:/home/badra/.itheris/run/itheris.sock
```

### Read File
```bash
echo '{"intent":"read_file","target":"warden","params":{"path":"/tmp/test.txt"}}' | socat - UNIX-CONNECT:/home/badra/.itheris/run/itheris.sock
```

## Security Notes

- High-risk actions (execute, write_file, network_request) require a `flow_token` for approval when `ITHERIS_STRICT_CONFIRMATION` is enabled
- The system uses a fail-closed security model - unknown intent/target combinations are automatically vetoed
- All IPC communications should use the canonical socket path: `/home/badra/.itheris/run/itheris.sock`

## See Also

- [API Documentation](./API.md)
- [Security Model](./SECURITY.md)
- [Testing Guide](./TESTING.md)
