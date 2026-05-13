#!/usr/bin/env python3
"""
seed_hippocampus.py - Inject 5,000 mock Experience rows into the ITHERIS SQLite Hippocampus database.

This utility populates the experiences table with synthetic data for testing
high-volume data ingestion, filtering, and memory optimization capabilities.

Usage:
    python3 seed_hippocampus.py [--count 5000] [--db-path /path/to/itheris_memory.db]
"""

import sqlite3
import random
import argparse
import os
import json
from datetime import datetime, timedelta
import hashlib

# Configuration
DEFAULT_COUNT = 5000
DEFAULT_DB_PATH = os.path.expanduser("~/.itheris/data/itheris_memory.db")

# Categories for synthetic experiences
CATEGORIES = [
    "command", "goal", "learning", "error", "recon",
    "system", "security", "network", "file_ops", "memory"
]

# Sample actions for realism
ACTIONS = [
    "check_memory_usage", "compact_gc", "clear_logs", "verify_processes",
    "scan_network", "index_documents", "backup_state", "optimize_runtime",
    "run_self_diagnostic", "update_embeddings", "cleanup_cache",
    "purge_temp_files", "rotate_logs", "verify_integrity", "sync_state",
    "analyze_performance", "check_disk_space", "verify_security",
    "reindex_knowledge", "prune_connections", "hebbian_competition",
    "normalize_weights", "calculate_gradient", "send_pruning_proposal",
    "read_system_logs", "write_journal_entry", "execute_command",
    "validate_checksum", "refresh_tokens", "rotate_keys"
]

# Sample prompts for synthetic data
PROMPT_TEMPLATES = [
    "System health check at cycle {cycle}",
    "Memory optimization request for subsystem {subsystem}",
    "Security scan target: {target}",
    "Performance analysis for {component}",
    "Routine maintenance task #{task_id}",
    "Goal evaluation: {goal_description}",
    "Learning from interaction {interaction_id}",
    "Error recovery attempt #{attempt}",
    "Knowledge base update for {domain}",
    "Proactive system optimization #{opt_id}"
]

# Subsystems and components for realistic data
SUBSYSTEMS = [
    "neural_core", "memory_manager", "ipc_layer", "sensory_input",
    "motor_output", "planner", "goal_engine", "security_layer",
    "communication", "power_management", "thermal_control", "storage"
]

COMPONENTS = [
    "CPU scheduler", "GPU allocator", "RAM controller", "I/O manager",
    "Network stack", "File system", "Process monitor", "Thread pool",
    "Cache manager", "Buffer pool", "Event queue", "State machine"
]

TARGETS = [
    "localhost", "192.168.1.1", "10.0.0.50", "gateway", "dns_server",
    "api.endpoint", "database.server", "file.server", "monitor.service"
]

DOMAINS = [
    "navigation", "manipulation", "perception", "planning",
    "communication", "diagnostics", "security", "optimization"
]


def generate_metadata(category, action, success):
    """Generate realistic metadata for an experience."""
    metadata = {
        "source": "synth_generator_v1",
        "batch_id": hashlib.md5(f"{datetime.now().isoformat()}{random.random()}".encode()).hexdigest()[:8],
        "confidence": round(random.uniform(0.1, 0.95), 2),
        "energy_cost": round(random.uniform(0.01, 0.5), 3),
        "duration_ms": random.randint(10, 5000),
        "attempt_number": random.randint(1, 5),
        "context": {
            "system_load": round(random.uniform(0.1, 0.9), 2),
            "memory_pressure": round(random.uniform(0.1, 0.9), 2),
            "active_goals": random.randint(1, 5)
        }
    }

    if category == "learning":
        metadata["learning_rate"] = round(random.uniform(0.001, 0.1), 4)
        metadata["gradient_norm"] = round(random.uniform(0.01, 2.0), 3)
    elif category == "recon":
        metadata["scan_type"] = random.choice(["basic", "stealth", "deep"])
        metadata["ports_found"] = random.randint(0, 65535)
    elif category == "error":
        metadata["error_code"] = random.choice([400, 403, 404, 500, 503, -1])
        metadata["stack_trace_available"] = random.choice([True, False])

    return metadata


def generate_timestamp(base_time, offset_minutes):
    """Generate a timestamp offset from base time."""
    dt = base_time + timedelta(minutes=offset_minutes)
    return dt.strftime("%Y-%m-%dT%H:%M:%S")


def create_database_if_needed(db_path):
    """Create the database and table if they don't exist."""
    os.makedirs(os.path.dirname(db_path), exist_ok=True)

    conn = sqlite3.connect(db_path)
    cursor = conn.cursor()

    # Create experiences table matching the schema expected by SQLiteMemory.jl
    cursor.execute('''
        CREATE TABLE IF NOT EXISTS experiences (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp TEXT NOT NULL,
            prompt TEXT NOT NULL,
            action TEXT NOT NULL,
            result TEXT,
            success INTEGER DEFAULT 1,
            metadata TEXT,
            category TEXT DEFAULT 'general'
        )
    ''')

    # Create indexes for performance
    cursor.execute('CREATE INDEX IF NOT EXISTS idx_experiences_timestamp ON experiences(timestamp)')
    cursor.execute('CREATE INDEX IF NOT EXISTS idx_experiences_category ON experiences(category)')
    cursor.execute('CREATE INDEX IF NOT EXISTS idx_experiences_action ON experiences(action)')
    cursor.execute('CREATE INDEX IF NOT EXISTS idx_experiences_success ON experiences(success)')

    conn.commit()
    conn.close()


def seed_database(db_path, count):
    """Seed the database with synthetic experience rows."""
    print(f"[seed_hippocampus] Seeding {count} experiences into {db_path}")

    create_database_if_needed(db_path)

    conn = sqlite3.connect(db_path)
    cursor = conn.cursor()

    # Check existing count
    cursor.execute("SELECT COUNT(*) FROM experiences")
    existing = cursor.fetchone()[0]
    print(f"[seed_hippocampus] Existing rows: {existing}")

    base_time = datetime.now() - timedelta(days=30)
    batch_size = 100
    inserted = 0

    for batch_start in range(0, count, batch_size):
        batch_end = min(batch_start + batch_size, count)
        rows = []

        for i in range(batch_start, batch_end):
            category = random.choice(CATEGORIES)
            action = random.choice(ACTIONS)
            success = random.random() > 0.15  # 85% success rate

            # Generate prompt
            template = random.choice(PROMPT_TEMPLATES)
            prompt = template.format(
                cycle=i,
                subsystem=random.choice(SUBSYSTEMS),
                target=random.choice(TARGETS),
                component=random.choice(COMPONENTS),
                task_id=i,
                goal_description=f"Optimize {random.choice(COMPONENTS)}",
                interaction_id=i * 10,
                attempt=random.randint(1, 3),
                domain=random.choice(DOMAINS),
                opt_id=i
            )

            # Generate result
            if success:
                results = [
                    f"Completed successfully. Performance metric: {random.uniform(0.7, 1.0):.3f}",
                    f"Operation finished. Processed {random.randint(100, 10000)} items",
                    f"Success. Resource utilization: {random.uniform(0.3, 0.8):.2f}",
                    f"Task completed in {random.randint(10, 500)}ms",
                    f"Achieved target performance: {random.uniform(0.85, 0.99):.2f}"
                ]
                result = random.choice(results)
            else:
                results = [
                    f"Failed: timeout after {random.randint(1000, 10000)}ms",
                    f"Error: resource exhaustion detected",
                    f"Partial failure: {random.randint(1, 10)} steps completed out of {random.randint(10, 50)}",
                    f"Failed: validation error in subsystem {random.choice(SUBSYSTEMS)}",
                    f"Aborted: exceeded retry limit"
                ]
                result = random.choice(results)

            # Generate metadata
            metadata = generate_metadata(category, action, success)
            metadata_json = json.dumps(metadata)

            timestamp = generate_timestamp(base_time, random.randint(0, 30 * 24 * 60))

            rows.append((
                timestamp,
                prompt,
                action,
                result,
                1 if success else 0,
                metadata_json,
                category
            ))

        # Batch insert
        cursor.executemany('''
            INSERT INTO experiences (timestamp, prompt, action, result, success, metadata, category)
            VALUES (?, ?, ?, ?, ?, ?, ?)
        ''', rows)

        inserted += len(rows)

        if inserted % 500 == 0:
            conn.commit()
            print(f"[seed_hippocampus] Progress: {inserted}/{count} rows inserted ({inserted * 100 // count}%)")

    conn.commit()
    conn.close()

    # Verify
    conn = sqlite3.connect(db_path)
    cursor = conn.cursor()
    cursor.execute("SELECT COUNT(*) FROM experiences")
    final_count = cursor.fetchone()[0]
    cursor.execute("SELECT category, COUNT(*) FROM experiences GROUP BY category")
    category_stats = cursor.fetchall()
    cursor.execute("SELECT success, COUNT(*) FROM experiences GROUP BY success")
    success_stats = cursor.fetchall()
    conn.close()

    file_size = os.path.getsize(db_path)

    print(f"\n[seed_hippocampus] Seeding complete!")
    print(f"[seed_hippocampus] Total rows: {final_count}")
    print(f"[seed_hippocampus] Database size: {file_size / 1024 / 1024:.2f} MB")
    print(f"[seed_hippocampus] Category breakdown:")
    for cat, cnt in category_stats:
        print(f"  - {cat}: {cnt}")
    print(f"[seed_hippocampus] Success breakdown:")
    for success, cnt in success_stats:
        label = "success" if success == 1 else "failure"
        print(f"  - {label}: {cnt}")

    return final_count


def main():
    parser = argparse.ArgumentParser(
        description="Seed the ITHERIS Hippocampus database with synthetic experiences"
    )
    parser.add_argument(
        "--count", type=int, default=DEFAULT_COUNT,
        help=f"Number of experience rows to insert (default: {DEFAULT_COUNT})"
    )
    parser.add_argument(
        "--db-path", type=str, default=DEFAULT_DB_PATH,
        help=f"Path to SQLite database (default: {DEFAULT_DB_PATH})"
    )
    parser.add_argument(
        "--clear-first", action="store_true",
        help="Clear existing data before seeding"
    )

    args = parser.parse_args()

    if args.clear_first and os.path.exists(args.db_path):
        print(f"[seed_hippocampus] Clearing existing database: {args.db_path}")
        os.remove(args.db_path)

    count = seed_database(args.db_path, args.count)
    print(f"\n[seed_hippocampus] Ready for memory stress testing with {count} rows.")


if __name__ == "__main__":
    main()