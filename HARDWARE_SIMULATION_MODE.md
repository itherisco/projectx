# Hardware Simulation Mode

The ProjectX Jarvis system runs in hardware simulation mode for development environments where root privileges are not available.

## What's Simulated

- **Watchdog**: Software simulation mode (permission denied for /dev/watchdog)
- **GPIO**: Software simulation mode (permission denied for GPIO devices)
- **Heartbeat**: Software simulation mode (permission denied for hardware access)

## Why This Happens

Hardware access requires root privileges (`/dev/watchdog`, GPIO devices, etc.). In user-space development environments, these permissions are not available, so the system automatically falls back to software simulation.

## Impact

- **None on core functionality**: The daemon, Julia brain, IPC, and all security features work normally
- **No hardware watchdog**: The system uses a software watchdog instead of hardware watchdog
- **No GPIO access**: IoT features requiring GPIO will not work
- **Expected behavior**: This is normal for development environments

## Production Deployment

For production deployment on actual hardware:
1. Run with appropriate privileges (root or via sudo)
2. Ensure hardware devices are accessible (/dev/watchdog, GPIO, etc.)
3. The system will automatically detect and use real hardware when available

## Logs

You may see warnings like:
- "⚠️ Watchdog permission denied - running in software simulation mode"
- "⚠️ Watchdog device not found - running in software simulation mode"

These are expected and do not indicate a problem.
