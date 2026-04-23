# ITHERIS Deployment Requirements

> **Version:** 1.0.0  
> **Last Updated:** 2026-03-26  
> **Status:** MANDATORY - All fields must be configured before production deployment

---

## ⚠️ Critical: API Keys as Deployment Blockers

**All empty API key fields in [`config.toml`](config.toml) are deployment blockers.** The system implements a fail-closed security model and will not start or will operate in severely limited mode without proper credentials.

Before attempting to deploy or run ITHERIS in any environment, you must configure all required API keys documented below.

---

## Required API Keys Summary

| # | Config Location | Key Name | Service | Required for Production | Limited Mode |
|---|-----------------|----------|---------|------------------------|--------------|
| 1 | Line 11 | `stt_api_key` | Speech-to-Text (OpenAI Whisper) | **YES** | No |
| 2 | Line 15 | `tts_api_key` | Text-to-Speech (ElevenLabs) | **YES** | No |
| 3 | Line 20 | `vlm_api_key` | Vision Language Model (OpenAI/Anthropic) | **Recommended** | Yes |
| 4 | Line 132 | `api_key` | LLM (Primary Brain) | **YES - BLOCKER** | No |
| 5 | Lines 215-216 | `mqtt_username`, `mqtt_password` | MQTT Broker | Conditional | Yes |

---

## Detailed API Key Documentation

### 1. Speech-to-Text (STT) API Key

**Location:** [`config.toml:11`](config.toml:11)

```toml
stt_provider = "openai"
stt_api_key = ""  # ← REQUIRED
```

| Property | Value |
|----------|-------|
| **Service** | OpenAI Whisper API |
| **Purpose** | Converts spoken audio to text for voice commands |
| **How to Obtain** | 1. Go to [platform.openai.com](https://platform.openai.com)<br>2. Create an account or sign in<br>3. Navigate to API Keys section<br>4. Create a new secret key<br>5. Ensure you have Whisper API access enabled |
| **If Not Configured** | Voice input is completely unavailable. System will fail to process any audio-based commands. |
| **Limited Mode** | **No.** Voice interaction is completely disabled without this key. |
| **Cost** | Pay-per-use (approx $0.006/minute) |

---

### 2. Text-to-Speech (TTS) API Key

**Location:** [`config.toml:15`](config.toml:15)

```toml
tts_provider = "elevenlabs"
tts_api_key = ""  # ← REQUIRED
tts_voice_id = "21m00Tcm4TlvDq8ikWAM"
```

| Property | Value |
|----------|-------|
| **Service** | ElevenLabs AI Voice API |
| **Purpose** | Converts system responses to spoken audio for voice output |
| **How to Obtain** | 1. Go to [elevenlabs.io](https://elevenlabs.io)<br>2. Create a free account<br>3. Navigate to Profile → API Key<br>4. Copy your API key<br>5. (Optional) Browse Voice Library for custom voice IDs |
| **If Not Configured** | Voice output is completely unavailable. System cannot speak responses. |
| **Limited Mode** | **No.** Voice interaction is completely disabled without this key. |
| **Cost** | Free tier: 10,000 characters/month; Paid plans from $5/month |

---

### 3. Vision Language Model (VLM) API Key

**Location:** [`config.toml:20`](config.toml:20)

```toml
vlm_provider = "openai"
vlm_api_key = ""  # ← RECOMMENDED
```

| Property | Value |
|----------|-------|
| **Service** | OpenAI GPT-4V (Vision) or Anthropic Claude Vision |
| **Purpose** | Enables image analysis and visual understanding capabilities |
| **How to Obtain** | **OpenAI:**<br>1. Go to [platform.openai.com](https://platform.openai.com)<br>2. Use same key as STT/LLM or create separate<br>3. Ensure GPT-4 Vision access is enabled<br><br>**Anthropic:**<br>1. Go to [console.anthropic.com](https://console.anthropic.com)<br>2. Create API key with vision permissions |
| **If Not Configured** | Image analysis features are disabled. System can still process text but cannot interpret images. |
| **Limited Mode** | **Yes.** System operates normally without vision capabilities. |
| **Cost** | Pay-per-use (approx $0.01/image for GPT-4V) |

---

### 4. LLM (Large Language Model) API Key

**Location:** [`config.toml:132`](config.toml:132)

```toml
[llm]
provider = "openai"
api_key = ""  # ← REQUIRED - CRITICAL BLOCKER
model = "gpt-4"
```

| Property | Value |
|----------|-------|
| **Service** | OpenAI GPT-4 (or GPT-3.5-turbo, Anthropic Claude) |
| **Purpose** | **Primary cognitive engine.** All reasoning, decision-making, and language processing depends on this. |
| **How to Obtain** | 1. Go to [platform.openai.com](https://platform.openai.com)<br>2. Create account<br>3. Navigate to API Keys<br>4. Create new secret key<br>5. Add payment method (API calls are pay-per-use) |
| **If Not Configured** | **SYSTEM WILL NOT START.** This is the core brain - without it, the cognitive kernel cannot function at all. |
| **Limited Mode** | **No.** This is the most critical dependency. System cannot operate without it. |
| **Cost** | GPT-4: $0.03/1K input tokens, $0.06/1K output tokens |

> ⚠️ **WARNING:** This is the highest-priority blocker. Without this key, the entire ITHERIS cognitive system is non-functional.

---

### 5. MQTT Credentials

**Location:** [`config.toml:215-216`](config.toml:215)

```toml
[iot]
mqtt_username = ""  # ← CONDITIONAL
mqtt_password = ""  # ← CONDITIONAL
```

| Property | Value |
|----------|-------|
| **Service** | MQTT Broker (IoT device communication) |
| **Purpose** | Enables communication with IoT sensors and actuators |
| **How to Obtain** | 1. Configure your MQTT broker (e.g., Mosquitto, EMQX)<br>2. Create user credentials in broker config<br>3. Set appropriate ACLs for topic access |
| **If Not Configured** | If broker requires authentication, connection will fail. If broker allows anonymous, system will connect without credentials. |
| **Limited Mode** | **Yes.** IoT features are optional. System can run with local-only capabilities if MQTT is unavailable. |
| **Cost** | None (self-hosted broker) |

---

## Configuration Instructions

### Step 1: Edit config.toml

```bash
# Open the configuration file
nano config.toml
```

### Step 2: Fill in each required field

```toml
# Line 11: STT
stt_api_key = "sk-..."  # Your OpenAI key

# Line 15: TTS
tts_api_key = "..."  # Your ElevenLabs key

# Line 20: VLM (optional but recommended)
vlm_api_key = "sk-..."  # Your OpenAI or Anthropic key

# Line 132: LLM (CRITICAL - BLOCKER if empty)
api_key = "sk-..."  # Your OpenAI key

# Lines 215-216: MQTT (if using auth)
mqtt_username = "itheris"
mqtt_password = "secure_password_here"
```

### Step 3: Validate Configuration

```bash
# Run configuration validation
julia --project=adaptive-kernel -e '
using TOML
config = TOML.parsefile("config.toml")
required_keys = ["stt_api_key", "tts_api_key", "api_key"]
for key in required_keys
    val = get(config["communication"], key, "") * get(config["llm"], key, "")
    if isempty(val)
        println("WARNING: $key is empty!")
    end
end
println("Configuration check complete")
'
```

---

## Environment Variables Alternative

You can also configure API keys via environment variables:

```bash
# Export API keys before running
export OPENAI_API_KEY="sk-..."
export ELEVENLABS_API_KEY="..."
export MQTT_USERNAME="itheris"
export MQTT_PASSWORD="secure_password"
```

---

## Security Best Practices

1. **Never commit API keys to version control**
   - Add `config.toml` to `.gitignore` or use a separate secrets file
   - Use environment variables in production

2. **Rotate keys regularly**
   - Set reminders to rotate API keys every 90 days
   - Revoke old keys immediately if compromised

3. **Use least-privilege access**
   - Create separate API keys for different services
   - Set usage limits where possible

4. **Monitor usage**
   - Check API key usage regularly for anomalies
   - Set up billing alerts

---

## Deployment Checklist

Before deploying to production, verify:

- [ ] `stt_api_key` is configured (not empty)
- [ ] `tts_api_key` is configured (not empty)
- [ ] `api_key` (LLM) is configured (not empty) - **CRITICAL**
- [ ] `vlm_api_key` is configured (recommended, not empty)
- [ ] `mqtt_username` and `mqtt_password` configured (if broker requires auth)
- [ ] Configuration validated without errors
- [ ] API keys have sufficient quota/credits available

---

## Support

If you encounter issues configuring API keys:
- Review [DEPLOYMENT_GUIDE.md](DEPLOYMENT_GUIDE.md) for detailed instructions
- Check [SECURITY.md](../security/SECURITY.md) for security considerations
- Verify provider status pages for service outages