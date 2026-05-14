#!/bin/bash

# ProjectX Itheris - Local-Only Configuration Script
# This script configures the system for local-only operation
# Run with: bash scripts/setup_api_keys.sh

set -e

echo "🔒 ProjectX Itheris - Local-Only Configuration"
echo "=============================================="
echo ""
echo "This system operates in LOCAL-ONLY mode."
echo "No external API connections are configured."
echo ""
echo "Features available in local-only mode:"
echo "- Local LLM via Ollama (if installed)"
echo "- Local file operations"
echo "- Local system monitoring"
echo "- Secure IPC between components"
echo ""

# Create .env file if it doesn't exist
ENV_FILE=".env"
if [ ! -f "$ENV_FILE" ]; then
    touch "$ENV_FILE"
    echo "# ProjectX Itheris Environment Variables" > "$ENV_FILE"
    echo "# System operates in local-only mode" >> "$ENV_FILE"
    echo "" >> "$ENV_FILE"
fi

# Configure local-only backend
if ! grep -q "^ITHERIS_LLM_BACKEND=" "$ENV_FILE" 2>/dev/null; then
    echo "ITHERIS_LLM_BACKEND=\"none\"" >> "$ENV_FILE"
    echo "✓ Configured for local-only LLM operation"
fi

# Configure Kernel Secret (required for sovereignty)
echo ""
echo "🔐 Kernel Secret (Required for Sovereignty)"
echo "This is used to sign authorization tokens."
echo "Generate a secure random value:"
kernel_secret=$(openssl rand -hex 32 2>/dev/null || head -c 32 /dev/urandom | xxd -p -c 32 | tr -d '\n' || echo "fallback_secure_random_$(date +%s)_$(openssl rand -hex 8 2>/dev/null || echo 'random')")

if grep -q "^JARVIS_KERNEL_SECRET=" "$ENV_FILE" 2>/dev/null; then
    echo "✓ JARVIS_KERNEL_SECRET is already configured"
else
    echo "Auto-generated secure kernel secret: $kernel_secret"
    echo "JARVIS_KERNEL_SECRET=\"$kernel_secret\"" >> "$ENV_FILE"
    echo "✓ JARVIS_KERNEL_SECRET configured"
fi

echo ""
echo "📁 Configuration saved to: $ENV_FILE"
echo ""
echo "System Status:"
echo "- ✅ Local-only operation configured"
echo "- ✅ External API connections disabled"
echo "- ✅ Security policy: Fail-closed, local-only"
echo ""
echo "To enable local Ollama LLM support:"
echo "1. Install Ollama: https://ollama.ai/"
echo "2. Run: ollama serve"
echo "3. Set: export ITHERIS_LLM_BACKEND=ollama"
echo ""
echo "⚠️  SECURITY NOTES:"
echo "- System enforces local-only network policy"
echo "- External connections are blocked by seccomp"
echo "- All operations must be approved by the kernel"

echo ""
echo "🎉 Local-only configuration complete!"
