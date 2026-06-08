#!/bin/bash
# Real-time log monitor for ITHERIS logs
# Aggregates output from all .log files and generates markdown report

LOG_DIR="/home/badra/.itheris/logs"
REPORT_FILE="/home/badra/Documents/alpha/projectx/log_analysis_report.md"
STATE_FILE="/tmp/itheris_log_state.txt"

# Get list of log files (sorted by most recent first for processing)
get_log_files() {
    ls -1t "$LOG_DIR"/*.log 2>/dev/null
}

# Extract timestamp, level, and context from log line
parse_log_line() {
    local line="$1"
    local logfile="$2"
    local timestamp=""
    local level=""
    local context=""

    # ISO 8601 timestamp pattern (daemon.log format)
    if [[ "$line" =~ \[([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]+Z) ]]; then
        timestamp="${BASH_REMATCH[1]}"
    else
        timestamp=$(date -u +"%Y-%m-%dT%H:%M:%S.000Z")
    fi

    # Determine log level
    if [[ "$line" =~ ERROR|\[Error\] |\*\* ERROR |\*\*Error:\*\* ]]; then
        level="ERROR"
    elif [[ "$line" =~ Warning|WARN|⚠️ ]]; then
        level="WARNING"
    elif [[ "$line" =~ Info|INFO|\[Info\] ]]; then
        level="INFO"
    else
        level="OTHER"
    fi

    echo "$timestamp|$level|$line|$logfile"
}

# Generate markdown report
generate_report() {
    local key_events=""
    local errors=""
    local warnings=""
    local anomalies=""
    local last_update=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

    # Process all log files and collect recent entries
    for logfile in $(get_log_files); do
        while IFS= read -r line; do
            parsed=$(parse_log_line "$line" "$logfile")
            IFS='|' read -r timestamp level context _ <<< "$parsed"

            if [[ "$level" == "ERROR" ]]; then
                # Check for critical patterns
                if [[ "$context" =~ SECURITY\ VIOLATION|BRAIN\ VERIFICATION|FAIL-SHUT|corruption ]]; then
                    errors+="
- **$last_update** | **$level** | $(basename "$logfile")\n  - \`\`\`\n  $(echo "$context" | head -c 300)\n  \`\`\`"
                else
                    errors+="
- **$last_update** | **$level** | $(basename "$logfile")\n  - \`\`\`\n  $(echo "$context" | head -c 300)\n  \`\`\`"
                fi
            elif [[ "$level" == "WARNING" ]]; then
                if [[ "$context" =~ SECURITY|VIOLATION|FAIL|corruption|memory|RAM ]]; then
                    anomalies+="
- **$last_update** | **$level** | $(basename "$logfile")\n  - \`\`\`\n  $(echo "$context" | head -c 300)\n  \`\`\`"
                else
                    warnings+="
- **$last_update** | **$level** | $(basename "$logfile")\n  - \`\`\`\n  $(echo "$context" | head -c 300)\n  \`\`\`"
                fi
            else
                # Key events (INFO, etc)
                if [[ "$context" =~ BRAIN|BOOT|Ready|Initialized|started|IPC|socket ]]; then
                    key_events+="
- **$last_update** | **$level** | $(basename "$logfile")\n  - $(echo "$context" | head -c 200)"
                fi
            fi
        done < <(tail -n 50 "$logfile" 2>/dev/null)
    done

    # Write report
    cat > "$REPORT_FILE" << EOF
# ITHERIS Log Analysis Report — Real-time Monitoring

**Generated:** $last_update UTC  
**Log Source:** \`$LOG_DIR\`  
**Status:** 🟢 Live monitoring active

---

## Key Events

*Recently observed system events and initialization:*
$key_events

---

## Errors

*Critical and error-level entries detected:*
$errors

---

## Warnings

*Warning-level entries requiring attention:*
$warnings

---

## Anomalies

*Unusual patterns requiring investigation:*
$anomalies

---

## Monitoring Notes

- Report updates every 2 seconds via \`tail -f\` monitoring
- Timestamps are in ISO 8601 format
- Critical errors and anomalies are highlighted with **bold** text
- Stop monitoring with Ctrl+C

EOF
}

# Main monitoring loop
echo "Starting log monitoring... Press Ctrl+C to stop"
echo "Report will be written to: $REPORT_FILE"

# Initialize state with current file sizes
> "$STATE_FILE"
for logfile in $(get_log_files); do
    echo "$(basename "$logfile") $(wc -l < "$logfile" 2>/dev/null || echo 0)" >> "$STATE_FILE"
done

# Generate initial report
generate_report

# Monitor in background and update report
tail -f "$LOG_DIR"/*.log 2>/dev/null | while IFS= read -r line; do
    last_update=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    # Append to report (append only key new entries)
    echo "" >> "$REPORT_FILE"
    echo "<!-- Last update: $last_update -->" >> "$REPORT_FILE"
    # Regenerate full report periodically
    if [[ $(( $(date +%s) % 10 )) -eq 0 ]]; then
        generate_report
    fi
done

cleanup() {
    echo "Stopping log monitor..."
    exit 0
}
trap cleanup INT TERM