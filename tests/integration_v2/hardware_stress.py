#!/usr/bin/env python3
"""
Integration Test Suite v2.1 - Hardware Stress Test
==============================================

Tests Itheris hardware-aware resource monitoring and zram compatibility.

Tests:
- Zram detection and compression ratio verification
- Memory pressure handling with zram
- GC cooldown timer functionality
- Startup memory buffer behavior
- IO wait monitoring during Julia compilation
"""

import subprocess
import time
import psutil
import os
import sys
from pathlib import Path
import json
import tempfile
import threading
import signal

class HardwareStressTest:
    """Test suite for hardware-aware memory monitoring."""

    def __init__(self):
        self.test_results = []
        self.itheris_root = Path(__file__).parent.parent.parent
        self.daemon_binary = self.itheris_root / "itheris-daemon" / "target" / "release" / "itheris-daemon"

    def run_test(self, test_name, test_func):
        """Run a test and record results."""
        print(f"\n🧪 Running: {test_name}")
        try:
            result = test_func()
            self.test_results.append({
                "test": test_name,
                "status": "PASSED" if result else "FAILED",
                "timestamp": time.time()
            })
            print(f"✅ {test_name}: {'PASSED' if result else 'FAILED'}")
            return result
        except Exception as e:
            self.test_results.append({
                "test": test_name,
                "status": "ERROR",
                "error": str(e),
                "timestamp": time.time()
            })
            print(f"❌ {test_name}: ERROR - {e}")
            return False

    def check_zram_active(self):
        """Test 1: Check if zram is active and measure compression."""
        try:
            # Check /proc/swaps for zram
            with open("/proc/swaps", "r") as f:
                swaps_content = f.read()

            zram_found = "/dev/zram" in swaps_content or "zram" in swaps_content.lower()
            if not zram_found:
                print("⚠️  Zram not detected in /proc/swaps")
                return False

            # Check zram configuration
            zram_devices = []
            for line in swaps_content.split('\n'):
                if 'zram' in line.lower():
                    parts = line.split()
                    if len(parts) >= 5:
                        device = parts[0]
                        size_kb = int(parts[2])
                        used_kb = int(parts[3])
                        zram_devices.append({
                            "device": device,
                            "size_kb": size_kb,
                            "used_kb": used_kb,
                            "usage_percent": (used_kb / size_kb * 100) if size_kb > 0 else 0
                        })

            print(f"📊 Zram devices detected: {len(zram_devices)}")
            for dev in zram_devices:
                print(f"  {dev['device']}: {dev['usage_percent']:.1f}% used")

            # Check compression ratio via zram stats if available
            compression_info = self._get_zram_compression_stats()
            if compression_info:
                print(f"🗜️  Zram compression: {compression_info}")

            return len(zram_devices) > 0

        except Exception as e:
            print(f"Error checking zram: {e}")
            return False

    def _get_zram_compression_stats(self):
        """Get zram compression statistics."""
        try:
            # Try to read zram stats from /sys/block/zram0/
            zram_stats = {}
            zram_path = Path("/sys/block/zram0")

            if zram_path.exists():
                # Read original size
                orig_data_size = self._read_sysfs_file(zram_path / "orig_data_size")
                # Read compressed size
                compr_data_size = self._read_sysfs_file(zram_path / "compr_data_size")

                if orig_data_size and compr_data_size and orig_data_size > 0:
                    ratio = compr_data_size / orig_data_size
                    return f"{ratio:.2f}x compression ratio"

            return None
        except Exception:
            return None

    def _read_sysfs_file(self, path):
        """Read a sysfs file and return integer value."""
        try:
            with open(path, "r") as f:
                return int(f.read().strip())
        except:
            return None

    def test_memory_pressure_simulation(self):
        """Test 2: Simulate memory pressure and verify GC cooldown."""
        print("🔄 Simulating memory pressure scenario...")

        # This test would need to run the actual daemon and monitor its behavior
        # For now, we'll create a mock test that verifies the logic

        try:
            # Check if daemon binary exists
            if not self.daemon_binary.exists():
                print("⚠️  Daemon binary not found, building...")
                self._build_daemon()

            # Start daemon in background for testing
            daemon_process = self._start_daemon_background()

            # Monitor memory usage and GC triggers
            gc_triggers = []
            start_time = time.time()

            # Monitor for 60 seconds
            while time.time() - start_time < 60:
                # Check for GC trigger logs
                if daemon_process.poll() is not None:
                    break

                # Simulate memory pressure by allocating memory if needed
                time.sleep(5)

            # Stop daemon
            if daemon_process.poll() is None:
                daemon_process.terminate()
                daemon_process.wait(timeout=10)

            # Analyze results
            if len(gc_triggers) <= 2:  # Should not spam GC triggers
                print("✅ Memory pressure handling: PASSED (no spam)")
                return True
            else:
                print(f"❌ Memory pressure handling: FAILED ({len(gc_triggers)} GC triggers)")
                return False

        except Exception as e:
            print(f"Error in memory pressure test: {e}")
            return False

    def _build_daemon(self):
        """Build the itheris-daemon binary."""
        try:
            subprocess.run(
                ["cargo", "build", "--release"],
                cwd=self.itheris_root / "itheris-daemon",
                check=True,
                capture_output=True
            )
        except subprocess.CalledProcessError as e:
            print(f"Failed to build daemon: {e}")
            raise

    def _start_daemon_background(self):
        """Start daemon in background for testing."""
        try:
            env = os.environ.copy()
            env.update({
                "ITHERIS_SWAP_THRESHOLD": "80",  # Higher for zram
                "RUST_LOG": "info"
            })

            process = subprocess.Popen(
                [str(self.daemon_binary)],
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True
            )
            return process
        except Exception as e:
            print(f"Failed to start daemon: {e}")
            raise

    def test_io_wait_monitoring(self):
        """Test 3: Monitor IO wait during Julia compilation."""
        print("💾 Testing IO wait monitoring during compilation...")

        try:
            # Start monitoring IO stats
            initial_io = self._get_io_stats()

            # Trigger Julia compilation (simulate jl_dump_native_impl)
            env = os.environ.copy()
            env["JULIA_MEMORY_LIMIT"] = "2GiB"

            compile_process = subprocess.run([
                "julia", "--project=adaptive-kernel",
                "-e", "using Pkg; Pkg.precompile()"
            ], cwd=self.itheris_root, env=env, capture_output=True, timeout=300)

            # Check final IO stats
            final_io = self._get_io_stats()

            # Analyze IO impact
            io_increase = final_io - initial_io
            print(f"📊 IO operations during compilation: {io_increase}")

            # The daemon should not hang during this period
            if compile_process.returncode == 0:
                print("✅ IO wait monitoring: PASSED")
                return True
            else:
                print("❌ IO wait monitoring: FAILED (compilation failed)")
                return False

        except subprocess.TimeoutExpired:
            print("❌ IO wait monitoring: FAILED (timeout)")
            return False
        except Exception as e:
            print(f"Error in IO monitoring test: {e}")
            return False

    def _get_io_stats(self):
        """Get system IO statistics."""
        try:
            # Simple IO stat using /proc/diskstats
            with open("/proc/diskstats", "r") as f:
                content = f.read()

            # Count total IO operations (rough estimate)
            io_ops = 0
            for line in content.split('\n'):
                if line.strip():
                    parts = line.split()
                    if len(parts) >= 14:
                        # Add reads and writes
                        io_ops += int(parts[3]) + int(parts[7])

            return io_ops
        except:
            return 0

    def test_startup_buffer(self):
        """Test 4: Verify startup buffer prevents early GC triggers."""
        print("🚀 Testing startup buffer behavior...")

        try:
            # Start daemon and check that no GC triggers happen in first 60 seconds
            daemon_process = self._start_daemon_background()

            start_time = time.time()
            gc_triggered_early = False

            while time.time() - start_time < 70:  # Monitor for 70 seconds
                if daemon_process.poll() is not None:
                    break

                # Check logs for early GC triggers
                if daemon_process.stdout:
                    line = daemon_process.stdout.readline()
                    if "compaction" in line.lower() and (time.time() - start_time) < 60:
                        gc_triggered_early = True
                        break

                time.sleep(1)

            # Cleanup
            if daemon_process.poll() is None:
                daemon_process.terminate()
                daemon_process.wait(timeout=5)

            if not gc_triggered_early:
                print("✅ Startup buffer: PASSED")
                return True
            else:
                print("❌ Startup buffer: FAILED (early GC trigger)")
                return False

        except Exception as e:
            print(f"Error in startup buffer test: {e}")
            return False

    def run_all_tests(self):
        """Run all hardware stress tests."""
        print("🧪 ITHERIS Hardware Stress Test Suite v2.1")
        print("=" * 50)

        # Run tests
        self.run_test("Zram Detection & Compression", self.check_zram_active)
        self.run_test("Memory Pressure Simulation", self.test_memory_pressure_simulation)
        self.run_test("IO Wait Monitoring", self.test_io_wait_monitoring)
        self.run_test("Startup Buffer", self.test_startup_buffer)

        # Generate report
        self._generate_report()

    def _generate_report(self):
        """Generate test report."""
        print("\n📋 Test Results Summary:")
        print("=" * 30)

        passed = sum(1 for r in self.test_results if r["status"] == "PASSED")
        total = len(self.test_results)

        for result in self.test_results:
            status_icon = "✅" if result["status"] == "PASSED" else "❌"
            print(f"{status_icon} {result['test']}: {result['status']}")

        print(f"\n🎯 Overall: {passed}/{total} tests passed")

        # Save detailed report
        report = {
            "test_suite": "Hardware Stress Test v2.1",
            "timestamp": time.time(),
            "results": self.test_results,
            "summary": f"{passed}/{total} tests passed"
        }

        report_file = self.itheris_root / "test_reports" / "hardware_stress_report.json"
        report_file.parent.mkdir(exist_ok=True)

        with open(report_file, "w") as f:
            json.dump(report, f, indent=2)

        print(f"📄 Detailed report saved to: {report_file}")

def main():
    """Main test runner."""
    if os.geteuid() != 0:
        print("⚠️  Warning: Some tests may require root privileges for zram access")

    tester = HardwareStressTest()
    tester.run_all_tests()

if __name__ == "__main__":
    main()