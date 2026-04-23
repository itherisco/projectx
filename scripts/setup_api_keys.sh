#!/bin/bash

# ProjectX Jarvis - API Key Configuration Script
# This script helps configure API keys securely via environment variables
# Run with: bash scripts/setup_api_keys.sh

set -e

echo "🔐 ProjectX Jarvis - API Key Configuration"
echo "=========================================="
echo ""
echo "This script will help you configure API keys securely."
echo "Keys will be stored as environment variables, not in config files."
echo ""
echo "Required API keys:"
echo "1. GROQ_API_KEY - For LLM (free tier available)"
echo "2. OPENAI_API_KEY - For Whisper STT and GPT-4V vision (optional)"
echo "3. ELEVENLABS_API_KEY - For Text-to-Speech (optional)"
echo ""

# Create .env file if it doesn't exist
ENV_FILE=".env"
if [ ! -f "$ENV_FILE" ]; then
    touch "$ENV_FILE"
    echo "# ProjectX Jarvis Environment Variables" > "$ENV_FILE"
    echo "# Add this file to .gitignore" >> "$ENV_FILE"
    echo "" >> "$ENV_FILE"
fi

# Function to set environment variable
set_env_var() {
    local var_name=$1
    local description=$2
    local current_value=""

    # Check if already set in .env
    if grep -q "^${var_name}=" "$ENV_FILE" 2>/dev/null; then
        current_value=$(grep "^${var_name}=" "$ENV_FILE" | cut -d'=' -f2- | sed 's/^"//' | sed 's/"$//')
        if [ -n "$current_value" ]; then
            echo "✓ $var_name is already configured"
            return 0
        fi
    fi

    echo ""
    echo "$description"
    echo "Enter your $var_name (or press Enter to skip):"
    read -r api_key

    if [ -n "$api_key" ]; then
        # Remove existing entry if present
        sed -i "/^${var_name}=/d" "$ENV_FILE" 2>/dev/null || true

        # Add new entry
        echo "${var_name}=\"${api_key}\"" >> "$ENV_FILE"
        echo "✓ $var_name configured"
    else
        echo "⚠️  Skipped $var_name"
    fi
}

# Configure Groq API Key (required for basic functionality)
set_env_var "ITHERIS_GROQ_API_KEY" "🔑 Groq API Key (Required)
   - Sign up at: https://console.groq.com/
   - Use llama-3.1-8b-instant model (free tier)
   - This enables the core LLM functionality"

# Configure OpenAI API Key (optional, for Whisper STT and GPT-4V)
set_env_var "ITHERIS_OPENAI_API_KEY" "🔑 OpenAI API Key (Optional)
   - Enables Whisper speech-to-text
   - Enables GPT-4V vision capabilities
   - Required for voice and vision features"

# Configure ElevenLabs API Key (optional, for TTS)
set_env_var "ITHERIS_ELEVENLABS_API_KEY" "🔑 ElevenLabs API Key (Optional)
   - Enables high-quality text-to-speech
   - Sign up at: https://elevenlabs.io/
   - Enables voice responses"

# Configure Kernel Secret (required for sovereignty)
echo ""
echo "🔐 Kernel Secret (Required for Sovereignty)"
echo "This is used to sign authorization tokens."
echo "Generate a secure random value (64 characters):"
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
echo "Next steps:"
echo "1. Review the .env file and ensure all required keys are set"
echo "2. Load environment variables: source .env"
echo "3. Test the configuration: julia --project=adaptive-kernel -e 'using Pkg; Pkg.test()'"
echo ""
echo "⚠️  IMPORTANT SECURITY NOTES:"
echo "- Never commit the .env file to version control"
echo "- Add .env to your .gitignore file"
echo "- Keep API keys secure and rotate them regularly"
echo ""

# Check if .env is in .gitignore
if ! grep -q "\.env" .gitignore 2>/dev/null; then
    echo "⚠️  WARNING: .env is not in .gitignore"
    echo "Add the following line to .gitignore:"
    echo "  .env"
    echo ""
fi

echo "🎉 API key configuration complete!"
