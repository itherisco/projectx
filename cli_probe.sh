#!/bin/bash
# Lightweight zero-allocation shell client for Itheris Brain
# Probes socket and SQLite memory with raw JSON

set -e

SOCKET_PATH="${ITHERIS_SOCKET_PATH:-/run/itheris/itheris_actions.sock}"
SQLITE_PATH="${HOME}/.itheris/data/itheris_memory.db"

echo "═══════════════════════════════════════════════════════════════"
echo "ITHERIS Brain CLI Probe - Zero Allocation Client"
echo "═══════════════════════════════════════════════════════════════"

# Probe SQLite memory
echo ""
echo "[SQLite Memory Probe]"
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
c.execute('SELECT timestamp, prompt, action, result, success FROM experiences ORDER BY timestamp DESC LIMIT 5')
print('\n  Recent experiences:')
for r in c.fetchall():
    print(f'    [{r[0]}] {r[1][:40]}... -> {r[2]}')
conn.close()
"
else
    echo "  Database not found at $SQLITE_PATH"
fi

# Probe socket
echo ""
echo "[Socket Probe]"
if [[ -S "$SOCKET_PATH" ]]; then
    echo "Socket: $SOCKET_PATH"
    echo "  Sending heartbeat..."
    timeout 3 python3 -c "
import socket, json
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(2)
s.connect('$SOCKET_PATH')
# Use proper JSON structure with auth_token
payload = json.dumps({'intent':'heartbeat','target':'warden','params':{},'auth_token':'sanctioned_local_session'})
s.sendall((payload + '\n').encode())
resp = s.recv(4096)
s.close()
print('  Response:', json.loads(resp))
" 2>/dev/null || echo "  Socket alive but no response (authorization required)"
else
    echo "Socket not found at $SOCKET_PATH"
fi

# Cybersecurity threat test data injection
echo ""
echo "[Cybersecurity Threat Injection]"
echo "  Injecting test threat signatures into SQLite..."
python3 -c "
import sqlite3
from pathlib import Path
db = Path('$SQLITE_PATH')
conn = sqlite3.connect(str(db))
c = conn.cursor()

# Inject test threat data as learning using UPSERT to prevent duplicates
threats = [
    ('TCP SYN flood detection', 'Network security monitoring', 'Flag as potential DDoS reconnaissance', 0.85),
    ('CVE-2024 pattern matching', 'Vulnerability assessment', 'Cross-reference with exploit DB', 0.92),
    ('Port scan signature', 'Reconnaissance detection', 'Log source IP for correlation', 0.78),
]

for pattern, context, outcome, conf in threats:
    c.execute('''INSERT INTO learnings (timestamp, pattern, context, outcome, confidence, usage_count) 
                 VALUES (datetime(\"now\"), ?, ?, ?, ?, 1)
                 ON CONFLICT(pattern) 
                 DO UPDATE SET confidence = MAX(learnings.confidence, excluded.confidence)''',
              (pattern, context, outcome, conf))

conn.commit()
c.execute('SELECT pattern, confidence FROM learnings WHERE pattern LIKE ?', ('%TCP%SYN%',))
print('  Injected threat learnings:', c.fetchone())
conn.close()
"
echo "  Done."

# Query learned threat patterns
echo ""
echo "[Learned Threat Patterns]"
python3 -c "
import sqlite3
conn = sqlite3.connect('$SQLITE_PATH')
c = conn.cursor()
c.execute('SELECT pattern, outcome, confidence FROM learnings ORDER BY confidence DESC LIMIT 5')
print('  Top threat patterns:')
for r in c.fetchall():
    print(f'    [{r[2]:.2f}] {r[0][:35]} -> {r[1][:30]}')
conn.close()
"

echo ""
echo "═══════════════════════════════════════════════════════════════"