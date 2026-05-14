#!/usr/bin/env python3
"""
seed_hippocampus.py - Module 3: The Library (Massive Memory Stress)

Injects 5,000 mock "Experience" rows into the SQLite Hippocampus database.
Each experience represents a learning event with state, action, reward, and metadata.
"""

import sqlite3
import json
import random
import datetime
from pathlib import Path
import os

# Database configuration
DB_PATH = os.path.expanduser("~/.itheris/hippocampus.db")

def create_experience_table(cursor):
    """Create the experiences table if it doesn't exist."""
    cursor.execute('''
        CREATE TABLE IF NOT EXISTS experiences (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp TEXT NOT NULL,
            category TEXT NOT NULL,
            experience_type TEXT NOT NULL,
            content TEXT NOT NULL,
            metadata TEXT,
            priority REAL DEFAULT 1.0,
            created_at TEXT NOT NULL
        )
    ''')

def generate_mock_experience(idx):
    """Generate a single mock experience."""
    categories = [
        "learning", "action", "observation", "decision", "reflection",
        "memory", "goal", "error", "success", "adaptation"
    ]

    experience_types = [
        "task_completion", "goal_achievement", "error_recovery",
        "pattern_recognition", "decision_making", "resource_optimization",
        "system_monitoring", "user_interaction", "self_diagnostic",
        "capability_discovery"
    ]

    # Generate varied content based on type
    exp_type = random.choice(experience_types)
    category = random.choice(categories)

    if exp_type == "task_completion":
        content = f"Successfully completed task {idx}: {random.choice(['data_processing', 'network_scan', 'memory_cleanup', 'system_check'])}"
    elif exp_type == "goal_achievement":
        content = f"Achieved goal milestone {idx}: {random.choice(['optimization_target', 'security_check', 'performance_metric'])}"
    elif exp_type == "error_recovery":
        content = f"Recovered from error {idx}: {random.choice(['connection_timeout', 'memory_pressure', 'invalid_input'])}"
    elif exp_type == "pattern_recognition":
        content = f"Identified pattern {idx}: {random.choice(['usage_trend', 'anomaly_detection', 'behavior_prediction'])}"
    elif exp_type == "decision_making":
        content = f"Made decision {idx}: {random.choice(['resource_allocation', 'priority_adjustment', 'fallback_activation'])}"
    elif exp_type == "resource_optimization":
        content = f"Optimized resource usage {idx}: {random.choice(['memory_compaction', 'cpu_scheduling', 'network_buffering'])}"
    elif exp_type == "system_monitoring":
        content = f"System monitoring event {idx}: {random.choice(['health_check', 'performance_metric', 'security_scan'])}"
    elif exp_type == "user_interaction":
        content = f"User interaction {idx}: {random.choice(['command_received', 'feedback_provided', 'query_answered'])}"
    elif exp_type == "self_diagnostic":
        content = f"Self-diagnostic result {idx}: {random.choice(['integrity_check', 'consistency_validation', 'performance_assessment'])}"
    else:  # capability_discovery
        content = f"Discovered capability {idx}: {random.choice(['new_tool', 'improved_method', 'alternative_approach'])}"

    # Generate metadata
    metadata = {
        "experience_id": f"exp_{idx:04d}",
        "complexity": round(random.uniform(0.1, 1.0), 2),
        "confidence": round(random.uniform(0.5, 0.95), 2),
        "energy_cost": round(random.uniform(0.01, 0.5), 3),
        "success_rate": round(random.uniform(0.7, 1.0), 2),
        "relevance_score": round(random.uniform(0.1, 1.0), 2),
        "frequency": random.randint(1, 100),
        "tags": random.sample([
            "important", "routine", "critical", "experimental",
            "verified", "unverified", "high_priority", "low_priority"
        ], random.randint(1, 3))
    }

    # Calculate priority based on metadata
    priority = (
        metadata["relevance_score"] * 0.4 +
        metadata["frequency"] / 100.0 * 0.3 +
        metadata["confidence"] * 0.2 +
        (1.0 if "critical" in metadata["tags"] else 0.0) * 0.1
    )

    # Generate timestamp (spread over last 30 days)
    days_ago = random.randint(0, 30)
    hours_ago = random.randint(0, 23)
    minutes_ago = random.randint(0, 59)
    timestamp = datetime.datetime.now() - datetime.timedelta(
        days=days_ago, hours=hours_ago, minutes=minutes_ago
    )

    return {
        "timestamp": timestamp.isoformat(),
        "category": category,
        "experience_type": exp_type,
        "content": content,
        "metadata": json.dumps(metadata),
        "priority": round(priority, 3),
        "created_at": datetime.datetime.now().isoformat()
    }

def seed_hippocampus(num_experiences=5000):
    """Seed the hippocampus with mock experiences."""
    print(f"Seeding hippocampus with {num_experiences} mock experiences...")

    # Ensure directory exists
    db_dir = os.path.dirname(DB_PATH)
    os.makedirs(db_dir, exist_ok=True)

    # Connect to database
    conn = sqlite3.connect(DB_PATH)
    cursor = conn.cursor()

    try:
        # Create table
        create_experience_table(cursor)

        # Generate and insert experiences
        experiences = []
        for i in range(1, num_experiences + 1):
            exp = generate_mock_experience(i)
            experiences.append((
                exp["timestamp"],
                exp["category"],
                exp["experience_type"],
                exp["content"],
                exp["metadata"],
                exp["priority"],
                exp["created_at"]
            ))

            # Progress indicator
            if i % 500 == 0:
                print(f"Generated {i}/{num_experiences} experiences...")

        # Bulk insert
        print("Inserting experiences into database...")
        cursor.executemany('''
            INSERT INTO experiences
            (timestamp, category, experience_type, content, metadata, priority, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
        ''', experiences)

        # Create indexes for better performance
        print("Creating database indexes...")
        cursor.execute('CREATE INDEX IF NOT EXISTS idx_category ON experiences(category)')
        cursor.execute('CREATE INDEX IF NOT EXISTS idx_priority ON experiences(priority DESC)')
        cursor.execute('CREATE INDEX IF NOT EXISTS idx_timestamp ON experiences(timestamp DESC)')
        cursor.execute('CREATE INDEX IF NOT EXISTS idx_experience_type ON experiences(experience_type)')

        conn.commit()

        # Verify count
        cursor.execute('SELECT COUNT(*) FROM experiences')
        final_count = cursor.fetchone()[0]

        print("✅ Seeding completed successfully!")
        print(f"   Total experiences in database: {final_count}")
        print(f"   Database location: {DB_PATH}")

        # Show sample statistics
        cursor.execute('SELECT category, COUNT(*) FROM experiences GROUP BY category ORDER BY COUNT(*) DESC LIMIT 5')
        category_stats = cursor.fetchall()

        cursor.execute('SELECT AVG(priority), MIN(priority), MAX(priority) FROM experiences')
        priority_stats = cursor.fetchone()

        print("\n📊 Sample Statistics:")
        print(f"   Top categories: {category_stats}")
        print(f"   Priority range: {priority_stats[1]:.3f} - {priority_stats[2]:.3f} (avg: {priority_stats[0]:.3f})")

        return True

    except Exception as e:
        print(f"❌ Error seeding hippocampus: {e}")
        conn.rollback()
        return False

    finally:
        conn.close()

if __name__ == "__main__":
    import sys

    # Check memory usage before starting
    if hasattr(os, 'sysconf'):
        try:
            page_size = os.sysconf('SC_PAGESIZE')
            phys_pages = os.sysconf('SC_PHYS_PAGES')
            total_memory = page_size * phys_pages / (1024 * 1024 * 1024)  # GB
            print(f"ℹ️  System memory: {total_memory:.1f}GB")
        except:
            pass

    # Run seeding
    success = seed_hippocampus(5000)

    if success:
        print("\n🎉 Hippocampus seeding completed successfully!")
        print("   Ready for Module 3: The Library memory stress testing.")
    else:
        print("\n💥 Hippocampus seeding failed!")
        sys.exit(1)