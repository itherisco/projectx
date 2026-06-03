# Warden-Proxy Pattern - Upgrade 2.1 Security Architecture

## Overview

The Warden-Proxy Pattern implements a critical security boundary where the Julia cognitive kernel outputs declarative intents, while the Rust Warden holds OAuth credentials and executes authenticated HTTPS requests.

## Architecture Diagram

```
┌─────────────────────────────────────────────────────────────────┐
│                        WARDEN-PROXY PATTERN                        │
├─────────────────────────────────────────────────────────────────┤
│                                                                  │
│  JULIA CORTEX (Unprivileged)         RUST WARDEN (Privileged)   │
│  ┌─────────────────────────┐         ┌─────────────────────────┐ │
│  │ ItherisAssistant.process │───────▶│ WorkspaceWarden.execute │ │
│  │ inbox!()                │  ZMQ   │ intent()                │ │
│  │                         │ Intent │                         │ │
│  │ sends: IntentRequest{   │        │ holds: access_token     │ │
│  │   intent: "fetch_...",   │ ◀──────│ in Arc<Mutex<String>>   │ │
│  │   payload: {...}        │  JSON  │ (never serialized)      │ │
│  └─────────────────────────┘        └───────────┬─────────────┘ │
│                                                  │                │
│                                                  ▼                │
│  ┌─────────────────────────────────────────────────────────────┐  │
│  │              Encrypted Vault (AES-256-GCM)                 │  │
│  │                                                             │  │
│  │  - Tokens encrypted with Argon2id-derived key               │  │
│  │  - Key derived from JARVIS_EVENT_LOG_KEY + salt             │  │
│  │  - Optional TPM sealing to PCR 17/18                         │  │
│  └─────────────────────────────────────────────────────────────┘  │
│                                                                  │
└─────────────────────────────────────────────────────────────────┘
```

## OAuth Token Lifecycle

### 1. Bootstrap Authentication
```julia
# Initial OAuth flow (one-time setup)
# User visits Google OAuth URL, grants consent
# Authorization code exchanged for refresh token via Rust
warden.initialize(client_id, client_secret, refresh_token)
```

### 2. Token Refresh (Rust-side)
```rust
// google_workspace.rs
async fn refresh_access_token(&self) -> Result<(), GoogleWorkspaceError> {
    let refresh_token = get_global(OAUTH_REFRESH_TOKEN_KEY)?;
    let client_id = get_global(OAUTH_CLIENT_ID_KEY)?;
    let client_secret = get_global(OAUTH_CLIENT_SECRET_KEY)?;
    
    // POST to oauth2.googleapis.com/token with refresh token
    // Store new access_token in Arc<Mutex<String>> (never serialized)
}
```

### 3. Intent Execution
```julia
# ItherisAssistant.jl - declarative intent
raw_inbox = dispatch_to_warden("fetch_recent_emails", Dict("max_results" => 20))

# Rust Warden - secure execution
match intent {
    "fetch_recent_emails" => {
        let token = self.access_token.lock().await;  // In-memory only
        client.get("https://gmail.googleapis.com/...")
            .bearer_auth(&*token)  // Token never leaves Rust
            .send()
            .await
    }
}
```

## Security Properties

| Property | Implementation |
|----------|----------------|
| Token Isolation | OAuth tokens held in Rust `Arc<Mutex<String>>`, never serialized to disk or sent over IPC |
| Encryption at Rest | AES-256-GCM with Argon2id key derivation via `SecretsManager` |
| Hardware Binding | Optional TPM sealing to PCR 17/18 via `tss-esapi` |
| Memory Safety | Secrets wiped on vault lock; zero-filled before deallocation |
| Fail-Closed | Any decryption/vault failure returns empty/zero values |
| ZMQ Sanitization | Only API response data crosses IPC boundary, never credentials |

## Environment Variables

```bash
# Required for encrypted vault
JARVIS_EVENT_LOG_KEY=<32-byte-base64>  # Vault encryption key

# Optional: ZMQ ports
ITHERIS_ZMQ_WORKSPACE_SOCKET=tcp://127.0.0.1:5555
ITHERIS_ZMQ_INTENTS_SOCKET=tcp://127.0.0.1:5556

# TPM (optional)
TPM_AVAILABLE=true  # Enables hardware sealing
```

## Intent Types

| Intent | Payload | Description |
|--------|---------|-------------|
| `fetch_recent_emails` | `{max_results, query}` | List inbox messages |
| `create_calendar_block` | `{title, start, duration}` | Create calendar event |
| `stage_email_draft` | `{thread_id, draft_body}` | Save draft (not send) |
| `fetch_email_full` | `{message_id}` | Get full message content |

## Files Modified/Created

- `itheris-daemon/src/capabilities/google_workspace.rs` - Warden capability module
- `itheris-modules/CapabilityConnectors.jl` - Julia-side intent dispatch
- `adaptive-kernel/ipc/ItherisBridge.jl` - ZMQ intent functions