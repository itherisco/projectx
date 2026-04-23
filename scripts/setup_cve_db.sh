#!/bin/bash
# ============================================================================
# setup_cve_db.sh - Download and setup the AppThreat vulnerability database
# ============================================================================
#
# This script downloads the pre-compiled SQLite database containing the NVD
# (National Vulnerability Database) for local CVE lookups.
#
# Usage:
#   ./scripts/setup_cve_db.sh
#
# The database will be stored at: ~/.itheris/db/vdb.db
# Database size: ~700MB (updated every few hours)
#
# ============================================================================

set -e

# Configuration
DB_DIR="$HOME/.itheris/db"
DB_FILE="$DB_DIR/vdb.db"
DB_URL="https://github.com/AppThreat/vulnerability-db/releases/latest/download/vdb-app.db"

echo "=============================================="
echo "  CVE Database Setup for Itheris"
echo "=============================================="

# Create directory if it doesn't exist
mkdir -p "$DB_DIR"

# Check if database already exists
if [ -f "$DB_FILE" ]; then
    echo "[*] Database already exists at: $DB_FILE"
    echo "[*] Current size: $(du -h $DB_FILE | cut -f1)"
    echo ""
    echo "To re-download, delete the existing file and run this script again."
    exit 0
fi

echo "[*] Database directory: $DB_DIR"
echo "[*] Downloading CVE database..."
echo "[*] URL: $DB_URL"
echo ""
echo "This may take a few minutes (file is ~700MB)..."
echo ""

# Download the database with progress
curl -L --progress-bar "$DB_URL" -o "$DB_FILE"

# Verify the download
if [ -f "$DB_FILE" ]; then
    echo ""
    echo "[✓] Database downloaded successfully!"
    echo "[*] Size: $(du -h $DB_FILE | cut -f1)"
    echo "[*] Location: $DB_FILE"
    echo ""
    echo "=============================================="
    echo "  Setup Complete!"
    echo "=============================================="
    echo ""
    echo "You can now use CVELookup.jl for local CVE queries."
    echo ""
else
    echo "[✗] Failed to download database"
    exit 1
fi
