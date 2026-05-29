#!/bin/bash
# ITHERIS Brain CLI Probe - Enhanced Zero-Allocation Client
# Probes socket and SQLite memory with rich output

set -e

# Configuration
SOCKET_BASE="${ITHERIS_SOCKET_BASE:-/run/itheris}"
SOCKET_PATH="${ITHERIS_SOCKET_PATH:-${SOCKET_BASE}/itheris_actions.sock}"
SQLITE_DIR="${ITHERIS_DATA_DIR:-${HOME}/.itheris/data}"
SQLITE_PATH="${SQLITE_DIR}/itheris_memory.db"
HTTP_API="${ITHERIS_HTTP_API:-http://localhost:8080}"

# Colors for output (fallback if rich not available)
RED='\033[0;31m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
DIM='\033[0;2m'
NC='\033[0m' # No Color

print_header() {
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${CYAN}ITHERIS Brain CLI Probe - Enhanced Client${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
}

print_success() { echo -e "${GREEN}✓${NC} $1"; }
print_error() { echo -e "${RED}✗${NC} $1"; }
print_info() { echo -e "${CYAN}ℹ${NC} $1"; }
print_warning() { echo -e "${YELLOW}⚠${NC} $1"; }

probe_sqlite() {
    echo ""
    echo -e "${CYAN}[SQLite Memory Probe]${NC}"
    
    if [[ -f "$SQLITE_PATH" ]]; then
        echo "Database: $SQLITE_PATH"
        python3 -c "
import sqlite3, json
conn = sqlite3.connect('$SQLITE_PATH')
c = conn.cursor()
c.execute('SELECT COUNT(*) FROM experiences')
print('  Experiences:', c.fetchone()[0])
c.execute('SELECT COUNT(*) FROM learnings')
print('  Learnings:', c.fetchone()[0])
c.execute('SELECT COUNT(*) FROM knowledge_entries')
print('  Knowledge entries:', c.fetchone()[0])
c.execute('SELECT COUNT(*) FROM restricted_zones')
print('  Restricted zones:', c.fetchone()[0])
c.execute('SELECT COUNT(*) FROM known_devices')
print('  Known devices:', c.fetchone()[0])
conn.close()
"
    else
        print_error "Database not found at $SQLITE_PATH"
    fi
}

probe_socket() {
    echo ""
    echo -e "${CYAN}[Socket Probe]${NC}"
    
    # Check all three IPC sockets
    for sock_name in "itheris_actions.sock" "itheris_bridge.sock" "itheris_sensor.sock"; do
        sock_path="${SOCKET_BASE}/${sock_name}"
        if [[ -S "$sock_path" ]]; then
            print_success "Socket active: ${sock_name}"
        elif [[ -S "$sock_name" ]]; then
            print_success "Socket active: ${sock_name}"
        else
            print_info "Socket inactive: ${sock_name}"
        fi
    done
}

probe_http_api() {
    echo ""
    echo -e "${CYAN}[HTTP API Probe]${NC}"
    
    # Health check
    if curl -s -o /dev/null -w "%{http_code}" "${HTTP_API}/health" 2>/dev/null | grep -q "200"; then
        print_success "HTTP API responding: ${HTTP_API}"
    else
        print_info "HTTP API unavailable: ${HTTP_API}"
    fi
}

inject_threat_test() {
    echo ""
    echo -e "${CYAN}[Cybersecurity Threat Injection]${NC}"
    echo "  Injecting test threat signatures..."
    
    python3 -c "
import sqlite3
from pathlib import Path

sqlite_path = Path('$SQLITE_PATH')
if not sqlite_path.parent.exists():
    sqlite_path.parent.mkdir(parents=True, exist_ok=True)

conn = sqlite3.connect(str(sqlite_path))
c = conn.cursor()

# Create tables if they don't exist
c.execute('''CREATE TABLE IF NOT EXISTS learnings (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    timestamp TEXT,
    pattern TEXT UNIQUE,
    context TEXT,
    outcome TEXT,
    confidence REAL,
    usage_count INTEGER
)''')

# Inject test threat data
threats = [
    ('TCP SYN flood detection', 'Network security monitoring', 'Flag as potential DDoS reconnaissance', 0.85),
    ('CVE-2024 pattern matching', 'Vulnerability assessment', 'Cross-reference with exploit DB', 0.92),
    ('Port scan signature', 'Reconnaissance detection', 'Log source IP for correlation', 0.78),
]

for pattern, context, outcome, conf in threats:
    try:
        c.execute('''INSERT INTO learnings (timestamp, pattern, context, outcome, confidence, usage_count) 
                     VALUES (datetime('now'), ?, ?, ?, ?, 1)''',
                  (pattern, context, outcome, conf))
    except sqlite3.IntegrityError:
        pass  # Already exists

conn.commit()
print('  Inserted test threat signatures')
conn.close()
" 2>/dev/null && print_success "Threat injection complete" || print_warning "Threat injection skipped (DB may not exist)"
}

show_threat_patterns() {
    echo ""
    echo -e "${CYAN}[Learned Threat Patterns]${NC}"
    
    python3 -c "
import sqlite3
conn = sqlite3.connect('$SQLITE_PATH')
c = conn.cursor()
try:
    c.execute('SELECT pattern, outcome, confidence FROM learnings ORDER BY confidence DESC LIMIT 5')
    print('  Top threat patterns:')
    for r in c.fetchall():
        print(f'    [{float(r[2]):.2f}] {r[0][:40]}')
except sqlite3.OperationalError:
    print('  No patterns found (table may not exist)')
conn.close()
"
}

# Main execution
main() {
    print_header
    
    # Parse arguments
    case "${1:-}" in
        --sqlite|-s)
            probe_sqlite
            ;;
        --socket|-k)
            probe_socket  
            ;;
        --api|-a)
            probe_http_api
            ;;
        --threat)
            inject_threat_test
            ;;
        --patterns)
            show_threat_patterns
            ;;
        --all)
            probe_sqlite
            probe_socket
            probe_http_api
            inject_threat_test
            show_threat_patterns
            ;;
        --help|-h)
            echo "Usage: $0 [OPTIONS]"
            echo ""
            echo "Options:"
            echo "  --all, -a      Run all probes (default)"
            echo "  --sqlite, -s   Probe SQLite memory only"
            echo "  --socket, -k   Probe IPC sockets only"
            echo "  --api          Probe HTTP API only"
            echo "  --threat       Inject test threat signatures"
            echo "  --patterns     Show learned threat patterns"
            echo "  --help, -h     Show this help"
            exit 0
            ;;
        *)
            # Default: run all probes
            probe_sqlite
            probe_socket
            probe_http_api
            ;;
    esac
    
    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════════════${NC}"
}

main "$@"
