# ITHERIS Recovery System

This directory contains the recovery and backup management system for ITHERIS.

## Purpose

The recovery system provides:
- Automated backups of critical system state
- Point-in-time recovery capabilities
- State validation and corruption detection
- Rollback mechanisms for failed updates
- Disaster recovery procedures

## Directory Structure

```
recovery/
├── README.md              # This file
├── backups/               # Backup storage (auto-created)
│   ├── daily/
│   ├── weekly/
│   └── monthly/
├── snapshots/             # System state snapshots
├── procedures/            # Recovery procedures documentation
└── logs/                  # Recovery operation logs
```

## Recovery Types

### 1. State Snapshots
Capture in-memory state including:
- Episodic memories
- Active goals and plans
- Current context
- Session state

### 2. Persistent Backups
Database and file backups:
- SQLite databases (auth, knowledge graph, etc.)
- Configuration files
- Custom user data

### 3. Configuration Recovery
Backup and restore system configuration.

## Automated Recovery

The recovery system operates automatically:

| Schedule | Action |
|----------|--------|
| Every 5 min | State snapshot (in-memory) |
| Hourly | Incremental DB backup |
| Daily | Full backup to `backups/daily/` |
| Weekly | Compressed archive to `backups/weekly/` |
| Monthly | Long-term archive to `backups/monthly/` |

## RecoveryManager API

```julia
using Recovery

# Create recovery manager
rm = RecoveryManager()

# Manual snapshot
snapshot_id = create_snapshot(rm, "pre-update")

# Restore from snapshot
restore_snapshot(rm, snapshot_id)

# List available recovery points
points = list_recovery_points(rm)

# Verify backup integrity
verify_backup(rm, backup_id)

# Emergency recovery
emergency_restore(rm; to_date=nothing)
```

## Recovery Procedures

### Full System Recovery

1. Stop ITHERIS daemon
2. Locate most recent valid backup in `backups/`
3. Run: `julia scripts/recover.jl --backup-id=<id>`
4. Verify integrity: `julia scripts/verify.jl`
5. Restart ITHERIS

### Partial State Recovery

For memory/context recovery without full restart:
```julia
Recovery.restore_session_state(rm, snapshot_id)
```

### Corruption Recovery

If databases are corrupted:
1. Automatic detection triggers alert
2. Last known good backup is identified
3. Administrator prompted for recovery action
4. Automatic recovery available with `--auto-recover` flag

## Configuration

Recovery settings in `config.toml`:

```toml
[recovery]
enabled = true
snapshot_interval_minutes = 5
backup_retention_days = 30
compression_enabled = true
verify_backups = true
emergency_contact = "admin@example.com"
```

## Safety Features

- **Immutable backups**: Once written, backups cannot be modified
- **Checksums**: All backups include SHA256 checksums
- **Encryption**: Optional AES-256 encryption for sensitive backups
- **Version tracking**: Each backup includes system version info
- **Integrity verification**: Automatic verification of backup integrity

## Manual Operations

### Create Manual Backup
```bash
./run_itheris.sh --create-backup --name="pre-migration"
```

### List Recovery Points
```bash
./run_itheris.sh --list-recovery-points
```

### Restore Specific Point
```bash
./run_itheris.sh --restore --backup-id="2024-01-15-daily"
```

## Disaster Recovery

In case of complete system failure:

1. **Immediate**: System automatically attempts recovery from latest snapshot
2. **If failed**: Falls back to last hourly backup
3. **If corrupted**: Falls back to last daily backup
4. **Emergency**: Reinitializes with empty state, loads from monthly archive

Contact: See `emergency_contact` in configuration for escalation.
