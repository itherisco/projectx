SOVEREIGNTY VIOLATIONS REPORT
========================

Files that violate sovereignty by using Sockets.jl directly instead of SocketConnector:

1. legos/ActionEmitter.jl
   - Line 662: sock = Sockets.connect(WARDEN_SOCKET_PATH)
   - Violation: Direct socket communication bypassing SocketConnector

2. legos/ReconEngine.jl
   - Line 287: sock = Sockets.connect(SOCKET_PATH)
   - Violation: Direct socket communication in send_pulse_to_warden() function

3. legos/SocketClient.jl
   - Multiple lines: conn = Sockets.connect(ACTION_SOCKET)
   - Violation: Direct socket communication throughout module

4. legos/ResponseListener.jl
   - Line 173: conn = Sockets.connect(socket_path)
   - Violation: Direct socket communication for feedback socket


FILES THAT DO NOT VIOLATE SOVEREIGNTY:

- SocketConnector.jl: Legitimate FFI layer (allowed to use Sockets.jl)
- IoTBridge.jl: Uses Julia native open() for Unix socket access (acceptable)
- Test files: Legitimate need to test IPC directly
- adaptive-kernel/cognition/ActionEmitter.jl: Properly uses SocketConnector
