# ITHERIS Log Monitor

Enhanced real-time log monitor for Julia log files with comprehensive parsing and filtering capabilities.

## Quick Start

```bash
# Start monitoring with defaults
python3 log_monitor.py

# Or run in background
nohup python3 log_monitor.py &

# Filter to only ERROR level
python3 log_monitor.py --level ERROR

# Output as JSON
python3 log_monitor.py --format json

# Custom log directory and output file
python3 log_monitor.py --log-dir /var/log/julia --output /tmp/report.md
```

## Command-Line Options

| Option | Short | Default | Description |
|--------|-------|---------|-------------|
| `--log-dir` | | `/home/badra/.itheris/logs` | Directory containing log files |
| `--output` | `-o` | `./log_analysis_report.md` | Output report file path |
| `--format` | `-f` | `markdown` | Output format: markdown, json, or plain |
| `--level` | `-l` | `ALL` | Filter by log level: INFO, WARNING, ERROR, ALL |
| `--interval` | `-i` | `0.5` | Update interval in seconds for real-time monitoring |
| `--max-entries` | `-m` | `30` | Maximum entries per category |

## Features

### Log Parsing
- **Timestamps**: Extracts ISO 8601 timestamps (`2026-05-20T00:37:54.807Z`)
- **Log levels**: Automatically detects INFO, WARNING, ERROR levels
- **Julia errors**: Extracts error types (LoadError, ParseError, InterruptException, UndefVarError, TypeError, MethodError, ArgumentError, KeyError, OutOfMemoryError)
- **Stack traces**: Parses stack frames with file:line references, shows first 5 frames
- **Multi-line blocks**: Handles `┌ Warning/Error/Info:` blocks with `└` continuation markers

### Filtering & Output
- Filter by log level (INFO, WARNING, ERROR, or ALL)
- Three output formats:
  - **markdown**: Rich formatted report with sections and tables
  - **json**: Structured JSON for programmatic processing
  - **plain**: Simple text format for easy reading

### Real-time Monitoring
- Uses `tail -F` for efficient file following
- Periodic report updates configurable via `--interval`
- Graceful shutdown with Ctrl+C

### Error Handling
- Missing directories handled gracefully
- Malformed entries skipped without crashing
- File encoding issues handled with `errors='replace'`
- Permission errors reported but don't stop monitoring

## Monitored Files

- `daemon.log` - Rust daemon operations, security events, Julia brain lifecycle
- `julia_stderr.log` - Julia error output, warnings, multi-line structured logs
- `julia_stdout.log` - Julia standard output
- `db_recovery-*.log` - Database integrity check logs

## Report Location

Default: `/home/badra/Documents/alpha/projectx/log_analysis_report.md`

Configurable via `--output` or `-o` flag.

## Categories

- **Key Events** - System initialization, module loading, successful connections (bolded)
- **Errors** - Error-level entries with stack traces and file locations
  - Julia LoadError, ParseError, InterruptException extraction
  - Stack traces summarized (first 5 frames shown)
  - File locations extracted from stack traces
  - Critical errors highlighted in bold
- **Warnings** - Warning-level entries requiring attention
- **Anomalies** - Unusual patterns requiring investigation (bolded)

## Critical Patterns

Errors are marked as critical when they match:
- SECURITY VIOLATION
- BRAIN VERIFICATION REQUIRED
- Database corruption detected
- ParseError
- RustIPC connection failed
- Too many consecutive corruptions
- Max reconnection attempts reached

## Example Output

```markdown
# ITHERIS Log Analysis Report — Real-time Monitoring

**Generated:** 2026-06-06T23:14:58Z UTC
**Log Source:** `/home/badra/.itheris/logs`
**Level Filter:** ALL

---

## Errors

*Critical and error-level entries detected:*

**2026-05-20T00:36:59.808Z** | **ERROR** | `daemon.log`
  - 🚨 SECURITY VIOLATION: Julia Cortex attempting non-local connection
```

## Requirements

- Python 3.6+
- Standard library only (no external dependencies)