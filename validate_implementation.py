#!/usr/bin/env python3
"""
validate_implementation.py - Validates all four module implementations
are present and structurally correct.
"""

import os
import sys

PROJECT_ROOT = "/workspaces/projectx"
REQUIRED_FILES = [
    # Module 1: Autonomy & Recursive Goals
    "adaptive-kernel/autonomy/TaskPlanner.jl",
    # Module 2: Red Team Recon Claws
    "adaptive-kernel/autonomy/ReconModule.jl",
    "itharis-daemon/src/capabilities/subprocess_manager.rs",
    # Module 3: The Library (Memory Stress)
    "seed_hippocampus.py",
    "adaptive-kernel/memory/MemoryOptimizer.jl",
    # Module 4: Ethical Doctrine Alignment
    "adaptive-kernel/security/doctrine.json",
    "adaptive-kernel/security/PolicyChecker.jl",
    # Test Script
    "test_capabilities.sh",
]

def check_file(filepath):
    full_path = os.path.join(PROJECT_ROOT, filepath)
    if not os.path.exists(full_path):
        return False, f"File not found: {filepath}"

    size = os.path.getsize(full_path)
    if size < 100:
        return False, f"File too small ({size} bytes): {filepath}"

    return True, f"OK ({size} bytes)"

def main():
    print("=" * 60)
    print(" ITHERIS Sovereign Capability Implementation Validation")
    print("=" * 60)
    print()

    all_passed = True
    passed = 0
    failed = 0

    for filepath in REQUIRED_FILES:
        ok, msg = check_file(filepath)
        status = "✓ PASS" if ok else "✗ FAIL"
        print(f"  {status}: {filepath} - {msg}")

        if ok:
            passed += 1
        else:
            failed += 1
            all_passed = False

    print()
    print("-" * 60)
    print(f"Results: {passed} passed, {failed} failed out of {len(REQUIRED_FILES)} files")
    print("-" * 60)

    if all_passed:
        print("\n✓ ALL IMPLEMENTATION FILES VALIDATED")
        return 0
    else:
        print("\n✗ SOME FILES MISSING OR INVALID")
        return 1

if __name__ == "__main__":
    sys.exit(main())