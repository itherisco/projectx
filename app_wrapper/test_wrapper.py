#!/usr/bin/env python3
"""
Test script for the ITHERIS Application Wrapper.

Verifies:
1. Socket path detection
2. Basic imports
3. FastAPI app initialization
"""

import sys
import os

# Add parent to path
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

def test_imports():
    """Test that all required modules can be imported."""
    print("Testing imports...")
    
    # Test FastAPI imports
    from fastapi import FastAPI
    print("  ✓ FastAPI")
    
    from pydantic import BaseModel
    print("  ✓ Pydantic")
    
    # Test our app module
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import app_wrapper
    print("  ✓ app_wrapper module")
    
    # Check socket path
    socket_path = os.environ.get("ITHERIS_SOCKET_PATH", "/run/itheris/itheris_actions.sock")
    print(f"  Socket path: {socket_path}")
    
    return True

def test_fastapi_app():
    """Test FastAPI app initialization."""
    print("\nTesting FastAPI app...")
    
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from app_wrapper import app
    
    assert app.title == "ETHERIS Sovereign Gateway API"
    print(f"  ✓ App title: {app.title}")
    
    # Check routes
    routes = [r.path for r in app.routes]
    print(f"  Routes: {len(routes)} endpoints configured")
    
    return True

if __name__ == "__main__":
    try:
        test_imports()
        test_fastapi_app()
        print("\n✅ All tests passed!")
    except Exception as e:
        print(f"\n❌ Test failed: {e}")
        import traceback
        traceback.print_exc()
        sys.exit(1)
