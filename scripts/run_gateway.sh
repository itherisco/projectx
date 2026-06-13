#!/bin/bash
# =============================================================================
# ITHERIS Sovereign Gateway - INDEPENDENT EXECUTION REQUIRED
# =============================================================================
# This gateway script MUST run as an independent process OUTSIDE of Julia Brain.
# It is NOT invoked by the ITHERIS Brain system and should never be called from
# within Julia or the main itheris process.
#
# INDEPENDENCE REQUIREMENTS:
# - The gateway must run as a separate systemd service or background process
# - Network access is controlled via ITHERIS_GATEWAY_ALLOW_NETWORK=true
# - This runs OUTSIDE of the Warden's network restrictions (ports 80/443)
# - Allows outbound connections for feed fetching while Julia Brain remains isolated
#
# DO NOT integrate this into Julia Brain's execution flow.
# See scripts/itheris-gateway.service for systemd deployment.

set -euo pipefail

# Check for gateway network permission before sourcing defaults
# This allows the gateway to make outbound connections while Julia Brain remains isolated
GOT_GATEWAY_ALLOWANCE="${ITHERIS_GATEWAY_ALLOW_NETWORK:-false}"

# Source shared environment defaults
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/itheris_env_defaults.sh"

# Gateway paths - use configured or default
GATEWAY_INCOMING="${ITHERIS_GATEWAY_INCOMING:-${HOME}/.itheris/gateway/incoming}"
GATEWAY_ARCHIVE="${ITHERIS_GATEWAY_ARCHIVE:-${HOME}/.itheris/gateway/archive}"
GATEWAY_LOGS="${HOME}/.itheris/logs/gateway.log"

# Create directories
mkdir -p "${GATEWAY_INCOMING}" "${GATEWAY_ARCHIVE}" "$(dirname "${GATEWAY_LOGS}")"

# CVE Security feeds (immediate bug bounty data)
declare -a CVE_FEEDS=(
    "https://nvd.nist.gov/feeds/xml/cve/misc/nvd-rss.xml"
    "https://www.cisa.gov/news-events/cybersecurity-advisories/rss"
)

# Financial/Market feeds (for predictive/trading logic testing)
declare -a FINANCIAL_FEEDS=(
    "https://www.reuters.com/tools/rss_xml"
    "https://feeds.bloomberg.com/markets/rss.xml"
    "https://www.cnbc.com/rssfeed/10677144"  # CNBC Markets
    "https://www.investopedia.com/feed.xml"     # Investopedia
)

echo "🚀 Starting Sovereign Gateway..."
if [ "$GOT_GATEWAY_ALLOWANCE" = "true" ]; then
    echo "✅ Network access granted via ITHERIS_GATEWAY_ALLOW_NETWORK=true"
else
    echo "⚠️  Warning: Network access may be blocked by Warden (set ITHERIS_GATEWAY_ALLOW_NETWORK=true)"
fi
echo "📁 Incoming directory: ${GATEWAY_INCOMING}"
echo "📦 Archive directory: ${GATEWAY_ARCHIVE}"

# Show feed counts
echo "🔒 CVE/Security feeds: ${#CVE_FEEDS[@]}"
echo "📈 Financial/Market feeds: ${#FINANCIAL_FEEDS[@]}"
echo "📋 Total feeds to monitor: $((${#CVE_FEEDS[@]} + ${#FINANCIAL_FEEDS[@]}))"

# Feed type identifier
declare -A FEED_TYPES=()
for f in "${CVE_FEEDS[@]}"; do FEED_TYPES["$f"]="cve"; done
for f in "${FINANCIAL_FEEDS[@]}"; do FEED_TYPES["$f"]="financial"; done

# Function to fetch and sanitize a feed with type tagging
fetch_feed() {
    local url="$1"
    local feed_type="${FEED_TYPES[$url]:-unknown}"
    local timestamp=$(date +%s)
    local filename="feed_${feed_type}_${timestamp}.json"
    local tmp_file="${GATEWAY_INCOMING}/${filename}.tmp"
    local final_file="${GATEWAY_INCOMING}/${filename}"
    
    echo "[$(date -Iseconds)] Fetching: $url" >> "${GATEWAY_LOGS}"
    
    # Fetch with curl, sanitize HTML, create JSON
    if curl -s --max-time 30 --connect-timeout 10 "$url" 2>/dev/null | \
        sed -E 's/<script[^>]*>.*<\/script>//gi' \
        | sed -E 's/<style[^>]*>.*<\/style>//gi' \
        | sed -E 's/<!--[^>]*-->//gi' \
        | tr -s '[:space:]' ' ' \
        > "${tmp_file}.content" 2>/dev/null
    then
        # Create JSON wrapper with feed_type
        entry_count=$(grep -c '<item>' "${tmp_file}.content" 2>/dev/null || echo "0")
        jq -n \
            --arg url "$url" \
            --arg fetched "$(date -Iseconds)" \
            --arg content "$(cat "${tmp_file}.content")" \
            --argjson entries "$entry_count" \
            --arg type "$feed_type" \
            '{feed_url: $url, fetched_at: $fetched, sanitized_content: $content, content_type: "xml", entry_count: $entries, feed_type: $type}' \
            > "$tmp_file" 2>/dev/null
        
        mv "$tmp_file" "$final_file"
        rm -f "${tmp_file}.content"
        echo "[$(date -Iseconds)] ✅ Saved: $final_file" >> "${GATEWAY_LOGS}"
    else
        rm -f "$tmp_file" "${tmp_file}.content"
        echo "[$(date -Iseconds)] ❌ Failed: $url" >> "${GATEWAY_LOGS}"
    fi
}

# Combined feeds array
declare -a ALL_FEEDS=()
ALL_FEEDS+=("${CVE_FEEDS[@]}")
ALL_FEEDS+=("${FINANCIAL_FEEDS[@]}")

# Main loop - fetch feeds every 30 seconds
while true; do
    for feed in "${ALL_FEEDS[@]}"; do
        fetch_feed "$feed" || true
    done
    sleep "${REFRESH_INTERVAL:-30}"
done