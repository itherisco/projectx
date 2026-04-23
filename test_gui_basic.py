#!/usr/bin/env python3
"""
Basic test to verify the ITHERIS GUI components can be imported and instantiated.
"""

import sys
import os

def test_imports():
    """Test that all necessary modules can be imported."""
    # Add the gui directory to the path
    gui_path = os.path.join(os.path.dirname(__file__), 'gui')
    if gui_path not in sys.path:
        sys.path.insert(0, gui_path)
    
    try:
        import itheris_gui
        print("✓ Successfully imported itheris_gui module")
        
        # Test that we can access the main classes
        assert hasattr(itheris_gui, 'ITHERISApp')
        assert hasattr(itheris_gui, 'ITHERISClient')
        assert hasattr(itheris_gui, 'WakeWordEngine')
        assert hasattr(itheris_gui, 'MetricsSidebar')
        assert hasattr(itheris_gui, 'ChatPane')
        assert hasattr(itheris_gui, 'StatusBar')
        print("✓ All expected classes are present in the module")
        
        return True
    except ImportError as e:
        print(f"✗ Failed to import itheris_gui module: {e}")
        return False
    except Exception as e:
        print(f"✗ Unexpected error during import test: {e}")
        return False

def test_class_instantiation():
    """Test that we can instantiate the main classes (without GUI)."""
    # Add the gui directory to the path
    gui_path = os.path.join(os.path.dirname(__file__), 'gui')
    if gui_path not in sys.path:
        sys.path.insert(0, gui_path)
    
    try:
        import itheris_gui
        
        # Test instantiation of data classes (these don't require GUI)
        chat_entry = itheris_gui.ChatEntry("user", "test", "12:00:00")
        assert chat_entry.role == "user"
        assert chat_entry.content == "test"
        assert chat_entry.timestamp == "12:00:00"
        print("✓ ChatEntry instantiation works")
        
        metrics = itheris_gui.Metrics(phi=0.5, mcai=0.3)
        assert metrics.phi == 0.5
        assert metrics.mcai == 0.3
        print("✓ Metrics instantiation works")
        
        return True
    except Exception as e:
        print(f"✗ Error during class instantiation test: {e}")
        return False

if __name__ == '__main__':
    print("Testing ITHERIS GUI basic functionality...")
    print("=" * 50)
    
    success = True
    
    print("\n1. Testing imports:")
    if not test_imports():
        success = False
    
    print("\n2. Testing class instantiation:")
    if not test_class_instantiation():
        success = False
    
    print("\n" + "=" * 50)
    if success:
        print("✓ All basic tests passed!")
        sys.exit(0)
    else:
        print("✗ Some tests failed!")
        sys.exit(1)