#!/bin/bash
# setup.sh — Environment setup for Itheris Assistant extensions
# Run once before first launch: bash setup.sh

set -e

echo "═══════════════════════════════════════"
echo "  Itheris Assistant — Setup"
echo "═══════════════════════════════════════"

# ─── System Dependencies ──────────────────────────────────────────────────────

echo "[1/4] Checking system dependencies..."

# SoX for microphone capture
if ! command -v sox &>/dev/null; then
    echo "  Installing SoX..."
    sudo apt-get install -y sox libsox-fmt-all 2>/dev/null || \
    brew install sox 2>/dev/null || \
    echo "  WARNING: Could not install SoX. Voice input will be unavailable."
else
    echo "  ✅ SoX found: $(sox --version 2>&1 | head -1)"
fi

# mpg123 for TTS playback
if ! command -v mpg123 &>/dev/null; then
    echo "  Installing mpg123..."
    sudo apt-get install -y mpg123 2>/dev/null || \
    brew install mpg123 2>/dev/null || \
    echo "  WARNING: Could not install mpg123. TTS playback will use fallback."
else
    echo "  ✅ mpg123 found"
fi

# ─── Julia Packages ───────────────────────────────────────────────────────────

echo "[2/4] Installing Julia packages..."
julia --project=. -e '
using Pkg
pkgs = [
    "HTTP", "JSON", "Dates", "UUIDs", "Statistics",
    "LinearAlgebra", "SHA", "Printf", "Base64"
]
for p in pkgs
    try
        Pkg.add(p)
        println("  ✅ $p")
    catch e
        println("  ❌ $p: $e")
    end
end
Pkg.instantiate()
'

# ─── Data Directories ─────────────────────────────────────────────────────────

echo "[3/4] Creating data directories..."
mkdir -p data logs

# ─── Itheris Comm Interface ──────────────────────────────────────────────────

echo "[4/5] Compiling Itheris Comm Interface..."
(cd ui/itheris-comm && cargo build --release)
strip ui/itheris-comm/target/release/itheris-comm
echo "  ✅ Itheris Comm compiled and stripped"

# ─── Environment Template ─────────────────────────────────────────────────────

echo "[4/4] Creating .env template..."

if [ ! -f .env ]; then
cat > .env << 'EOF'
# Itheris Assistant — Environment Variables
# Copy this to .env and fill in your API keys.

# Required: OpenAI (for Whisper STT, GPT-4o reasoning, TTS)
OPENAI_API_KEY=sk-...

# Required for email/calendar: Google OAuth token
# Get via: https://developers.google.com/identity/protocols/oauth2
GOOGLE_OAUTH_TOKEN=ya29....

# Optional: OpenWeatherMap (free tier available)
# Get at: https://openweathermap.org/api
OPENWEATHER_API_KEY=...

# Optional: Brave Search API (privacy-focused)
# Get at: https://api.search.brave.com
BRAVE_SEARCH_API_KEY=...

# Optional: Anthropic Claude (alternative LLM)
ANTHROPIC_API_KEY=sk-ant-...

# System paths
USER_MODEL_PATH=data/user_profile.json
EVAL_LOG_PATH=data/eval_log.json
TRUST_LEVEL=3

# Itheris core (existing)
JULIA_PROJECT=.
JARVIS_CONFIG_PATH=config.toml
EVENTS_LOG_PATH=logs/events.jsonl
EOF
    echo "  ✅ .env template created — fill in your API keys"
else
    echo "  .env already exists — skipping"
fi

echo ""
echo "═══════════════════════════════════════"
echo "  Setup complete!"
echo ""
echo "  Next steps:"
echo "  1. Edit .env with your API keys"
echo "  2. source .env"
echo "  3. julia --project=. ItherisAssistant.jl          # voice mode"
echo "     julia --project=. ItherisAssistant.jl --text   # text mode"
echo "     julia --project=. ItherisAssistant.jl --eval-only  # run tests"
echo "═══════════════════════════════════════"
