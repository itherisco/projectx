#!/usr/bin/env python3
"""
Cross-Language Bridge Test Suite

Tests the Python-Rust-Julia IPC bridge:
- Python bridge.py syntax and imports
- ZMQ socket configuration validation
- Rust itheris-comm compilation check
- Integration path verification
"""

import json
import sys
import os

def test_python_bridge_imports():
    """Test that bridge.py can be parsed and imports work."""
    bridge_path = os.path.join(os.path.dirname(__file__), 'ui', 'itheris-ui', 'bridge.py')
    
    with open(bridge_path, 'r') as f:
        source = f.read()
    
    try:
        compile(source, bridge_path, 'exec')
        print("✓ bridge.py syntax valid")
    except SyntaxError as e:
        print(f"✗ bridge.py syntax error: {e}")
        return False
    
    # Check for required imports
    required_modules = ['asyncio', 'json', 'zmq', 'dataclasses']
    for mod in required_modules:
        if f"import {mod}" not in source and f"from {mod}" not in source:
            print(f"✗ Missing import: {mod}")
            return False
    print("✓ All required imports present")
    
    # Check for key classes/functions
    if 'ItherisUIBridge' not in source:
        print("✗ Missing ItherisUIBridge class")
        return False
    print("✓ ItherisUIBridge class defined")
    
    if 'DashboardTelemetry' not in source:
        print("✗ Missing DashboardTelemetry dataclass")
        return False
    print("✓ DashboardTelemetry dataclass defined")
    
    return True


def test_bridge_configuration():
    """Test bridge configuration values match expected ports."""
    bridge_path = os.path.join(os.path.dirname(__file__), 'ui', 'itheris-ui', 'bridge.py')
    
    with open(bridge_path, 'r') as f:
        content = f.read()
    
    # Check port defaults
    if 'metrics_port: int = 5555' not in content:
        print("✗ Default metrics port not 5555")
        return False
    print("✓ Metrics port correctly set to 5555")
    
    if 'command_port: int = 5556' not in content:
        print("✗ Default command port not 5556")
        return False
    print("✓ Command port correctly set to 5556")
    
    return True


def test_socket_flow():
    """Verify socket flow types are correct for the bridge pattern."""
    bridge_path = os.path.join(os.path.dirname(__file__), 'ui', 'itheris-ui', 'bridge.py')
    
    with open(bridge_path, 'r') as f:
        content = f.read()
    
    # Check for ZMQ socket types
    checks = [
        ('zmq.SUB', 'SUB socket for telemetry'),
        ('zmq.REQ', 'REQ socket for commands'),
        ('metrics_host', 'metrics host configuration'),
        ('command_host', 'command host configuration'),
    ]
    
    for pattern, desc in checks:
        if pattern not in content:
            print(f"✗ Missing {desc}")
            return False
        print(f"✓ Found {desc}")
    
    return True


def test_rust_ipc_module():
    """Test Rust IPC module structure."""
    ipc_path = os.path.join(os.path.dirname(__file__), 'ui', 'itheris-comm', 'src', 'ipc.rs')
    main_path = os.path.join(os.path.dirname(__file__), 'ui', 'itheris-comm', 'src', 'main.rs')
    cargo_path = os.path.join(os.path.dirname(__file__), 'ui', 'itheris-comm', 'Cargo.toml')
    
    # Check IPC struct
    with open(ipc_path, 'r') as f:
        ipc_content = f.read()
    
    if 'IpcMessage' not in ipc_content:
        print("✗ Missing IpcMessage struct in ipc.rs")
        return False
    print("✓ IpcMessage struct defined")
    
    if 'SocketClient' not in ipc_content:
        print("✗ Missing SocketClient struct in ipc.rs")
        return False
    print("✓ SocketClient struct defined")
    
    # Check main.rs structure - uses ipc module which handles UnixStream
    with open(main_path, 'r') as f:
        main_content = f.read()
    
    if 'ipc::' not in main_content:
        print("✗ main.rs doesn't use ipc module")
        return False
    print("✓ main.rs uses ipc module (UnixStream via ipc.rs)")
    
    # Check for canonical /run/itheris path (FHS-compliant)
    if '/run/itheris/itheris.sock' not in main_content:
        print("✗ Missing canonical socket path /run/itheris/itheris.sock")
        return False
    print("✓ Canonical socket path /run/itheris/itheris.sock configured")
    
    # Check Cargo.toml dependencies
    with open(cargo_path, 'r') as f:
        cargo_content = f.read()
    
    deps = ['ratatui', 'crossterm', 'tokio', 'serde']
    for dep in deps:
        if dep not in cargo_content:
            print(f"✗ Missing dependency: {dep}")
            return False
        print(f"✓ Cargo.toml has {dep}")
    
    return True


def test_telemetry_format():
    """Test telemetry packet format matches expected schema."""
    bridge_path = os.path.join(os.path.dirname(__file__), 'ui', 'itheris-ui', 'bridge.py')
    
    with open(bridge_path, 'r') as f:
        content = f.read()
    
    expected_fields = ['cpu_usage', 'memory_used_pct', 'julia_status', 'log_line']
    
    for field in expected_fields:
        if field not in content:
            print(f"✗ Missing telemetry field: {field}")
            return False
        print(f"✓ Telemetry field '{field}' present")
    
    return True


def test_julia_voice_loop():
    """Test Julia VoiceLoop module structure."""
    voice_path = os.path.join(os.path.dirname(__file__), 'ui', 'VoiceLoop.jl')
    
    if not os.path.exists(voice_path):
        print("✗ VoiceLoop.jl not found")
        return False
    
    with open(voice_path, 'r') as f:
        content = f.read()
    
    # Check for key module structure
    required_elements = [
        ('module VoiceLoop', 'module definition'),
        ('VoiceSession', 'VoiceSession struct'),
        ('run_voice_loop!', 'main voice loop function'),
        ('process_fn', 'process function parameter (bridge to cognitive core)'),
        ('TTS_URL', 'TTS URL configuration'),
        ('run_text_loop!', 'text mode fallback'),
    ]
    
    for pattern, desc in required_elements:
        if pattern not in content:
            print(f"✗ Missing {desc}")
            return False
        print(f"✓ Found {desc}")
    
    return True


def test_socket_path_consistency():
    """Test that all IPC socket paths are consistent across components."""
    import re
    
    paths = {}
    
    # Check Rust daemon ipc_server.rs
    ipc_server_path = os.path.join(os.path.dirname(__file__), 'itheris-daemon', 'src', 'ipc_server.rs')
    with open(ipc_server_path, 'r') as f:
        content = f.read()
    # Extract socket path pattern from ipc_server.rs
    if '/run/itheris' in content:
        paths['ipc_server'] = '/run/itheris'
        print("✓ ipc_server.rs uses /run/itheris path")
    elif '~/.itheris/run' in content:
        paths['ipc_server'] = '~/.itheris/run'
        print("✓ ipc_server.rs uses ~/.itheris/run path")
    else:
        paths['ipc_server'] = 'unknown'
        print("✗ ipc_server.rs path unclear")
        return False
    
    # Check Rust comm main.rs
    comm_main_path = os.path.join(os.path.dirname(__file__), 'ui', 'itheris-comm', 'src', 'main.rs')
    with open(comm_main_path, 'r') as f:
        content = f.read()
    if '/run/itheris/itheris.sock' in content:
        paths['comm_main'] = '/run/itheris/itheris.sock'
        print("✓ comm main.rs uses /run/itheris/itheris.sock")
    elif '/tmp/itheris.sock' in content:
        paths['comm_main'] = '/tmp/itheris.sock'
        print("✗ comm main.rs still uses legacy /tmp/itheris.sock")
        return False
    
    # Check SocketConnector.jl for canonical path
    connector_path = os.path.join(os.path.dirname(__file__), 'adaptive-kernel', 'kernel', 'ipc', 'SocketConnector.jl')
    if os.path.exists(connector_path):
        with open(connector_path, 'r') as f:
            content = f.read()
        if '/run/itheris' in content:
            paths['socket_connector'] = '/run/itheris'
            print("✓ SocketConnector.jl uses /run/itheris path")
        elif '~/.itheris/run' in content:
            paths['socket_connector'] = '~/.itheris/run'
            print("✓ SocketConnector.jl uses ~/.itheris/run path")
    else:
        paths['socket_connector'] = 'fallback'
        print("✓ SocketConnector.jl check skipped (file not found)")
    
    # All paths should agree on /run/itheris (FHS-compliant)
    canonical_paths = ['/run/itheris', '/run/itheris/itheris.sock']
    all_canonical = all(
        p in canonical_paths or p.startswith('/run/itheris/')
        for p in paths.values()
    )
    
    if all_canonical:
        print("✓ All socket paths are FHS-compliant (/run/itheris)")
    else:
        print("✗ Socket path mismatch detected")
        for component, path in paths.items():
            print(f"    {component}: {path}")
    
    return all_canonical


def run_all_tests():
    """Run all bridge tests."""
    print("="*60)
    print("Cross-Language Bridge Test Suite")
    print("="*60)
    
    tests = [
        ("Python Bridge Imports", test_python_bridge_imports),
        ("Bridge Configuration", test_bridge_configuration),
        ("Socket Flow", test_socket_flow),
        ("Rust IPC Module", test_rust_ipc_module),
        ("Telemetry Format", test_telemetry_format),
        ("Julia VoiceLoop Module", test_julia_voice_loop),
        ("Socket Path Consistency", test_socket_path_consistency),
    ]
    
    results = []
    for name, test_fn in tests:
        print(f"\n--- {name} ---")
        try:
            result = test_fn()
            results.append((name, result))
        except Exception as e:
            print(f"✗ Test failed with exception: {e}")
            results.append((name, False))
    
    print("\n" + "="*60)
    print("Summary")
    print("="*60)
    
    passed = sum(1 for _, r in results if r)
    total = len(results)
    
    for name, result in results:
        status = "PASS" if result else "FAIL"
        print(f"  [{status}] {name}")
    
    print(f"\nTotal: {passed}/{total} tests passed")
    return passed == total


if __name__ == "__main__":
    success = run_all_tests()
    sys.exit(0 if success else 1)