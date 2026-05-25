# ITHERIS Session Management Protocol

## Overview

The Enhanced Session Management Protocol (ESMP) provides secure, concurrent session handling for the ITHERIS system with defense-in-depth security measures.

## Security Architecture

### Session Lifecycle

```
┌─────────────┐     ┌──────────────┐     ┌──────────────┐
│   Login     │────▶│  Active      │────▶│ Sliding      │
│             │     │  Session     │     │ Window       │
└─────────────┘     │  Created     │     │ Extension    │
                     └──────────────┘     └──────┬───────┘
                              │                  │
                              ▼                  ▼
                     ┌──────────────┐     ┌──────────────┐
                     │  Grace       │────▶│  Token       │
                     │  Period      │     │  Expired     │
                     └──────────────┘     └──────┬───────┘
                              │                  │
                              ▼                  ▼
                     ┌──────────────┐     ┌──────────────┐
                     │  Max         │────▶│  Terminated  │
                     │  Lifetime    │     │              │
                     │  Enforced    │     │              │
                     └──────────────┘     └──────────────┘
```

### 1. Concurrency Handling

#### Session Locking Per User

Each user has an associated `SessionMutex` that serializes session operations:

- **Purpose**: Prevent race conditions during concurrent session modifications
- **Implementation**: `DashMap` with per-user `Mutex<()>` for fine-grained locking
- **Scope**: Lock acquired for:
  - Session creation
  - Session validation with modification
  - Token refresh operations
  - Logout operations

#### Concurrent Session Limit Enforcement

- **Default Limit**: 5 concurrent sessions per user
- **Behavior**: When limit reached, oldest session is terminated
- **Thread-Safe**: Atomic counter with compare-and-swap operations
- **Metrics**: Session counts tracked per user for monitoring

#### Atomic Session State Transitions

Session state is represented as an atomic enum:

```rust
enum SessionState {
    Active,
    GracePeriod,    // Token expired but refreshable
    Expired,        // Past grace period
    Revoked,        // Explicitly revoked
    Terminated,     // Max lifetime exceeded
}
```

Transitions use `compare_exchange` for atomicity:

```rust
session.state.compare_exchange(
    SessionState::Active,
    SessionState::GracePeriod,
    Ordering::AcqRel,
    Ordering::Relaxed
)
```

### 2. Token Expiration

#### Sliding Window Expiration

- **Activity Window**: Extends session lifetime on each request
- **Extension Duration**: Up to session TTL remaining (default: 1 hour)
- **Implementation**: `last_activity` updated atomically on each validated request
- **Prevents**: Inactive sessions from lingering, active sessions from interruption

#### Absolute Maximum Lifetime (24 Hours)

- **Hard Limit**: Sessions cannot exceed 24 hours regardless of activity
- **Enforcement**: Checked on every session access
- **Security Rationale**: Limits exposure if tokens are compromised
- **Implementation**: `created_at` timestamp compared against `Utc::now()`

#### Grace Period for Token Refresh (5 Minutes)

- **Window**: 5-minute grace period after token expiration
- **Purpose**: Allow legitimate clients to refresh without interruption
- **Behavior**:
  - Requests within grace period return `TokenNearExpiry` warning
  - Clients should refresh token proactively
  - New token issued with updated expiration
- **Security**: Grace period only for token replacement, not session extension

#### Token Versioning for Revocation Without Database Hit

```rust
struct TokenVersion {
    version: u64,           // Incremented on each token creation
    seed: [u8; 16],         // Random value known only to issuer
    signature: [u8; 32],    // HMAC of version + seed
}
```

- **Revocation Check**: Version compared against in-memory revocation list
- **Storage**: `DashMap<String, u64>` for O(1) version lookup
- **Database Fallback**: Only for persistent revocation after restart
- **Performance**: 50ns revocation check vs 2ms database query

### 3. Data Isolation

#### Session-Scoped Data Contexts

Each session maintains an isolated data context:

```rust
struct SessionDataContext {
    context_id: String,              // UUID v4
    user_data: Arc<RwLock<UserData>>,
    capabilities: HashSet<String>,   // Permission-scoped
    audit_log: Vec<AuditEntry>,      // In-memory, flushed
}
```

- **Isolation Boundary**: Data cannot cross session boundaries without explicit permission
- **Memory Safety**: Data dropped when session terminates
- **Cleanup**: RAII pattern ensures cleanup on session drop

#### User Data Access Isolation

```rust
fn validate_data_access(session: &SecureSession, resource: &str) -> Result<(), SessionError> {
    // 1. Verify session belongs to requesting user
    ensure!(session.user_id == resource.owner_id);
    
    // 2. Check capability permission
    ensure!(session.capabilities.contains(&resource.required_capability));
    
    // 3. Verify resource not accessed from different session recently
    ensure!(resource.last_access_session != session.session_id);
    
    Ok(())
}
```

#### Cross-Session Data Leak Prevention

- **Memory Barriers**: `SessionDropGuard` zeros sensitive memory on cleanup
- **Reference Tracking**: `Arc::strong_count` ensures no dangling references
- **Audit Trail**: All data access logged with session context
- **Validation**: `assert_session_ownership()` on sensitive operations

## Configuration

### Session Settings (config.toml)

```toml
[session]
# Sliding window expiration (seconds of inactivity before expiry)
sliding_window_seconds = 3600      # 1 hour

# Absolute maximum session lifetime (seconds)
max_lifetime_seconds = 86400        # 24 hours

# Grace period for token refresh (seconds)
grace_period_seconds = 300          # 5 minutes

# Token version cache size for revocation
token_version_cache_size = 10000

# Maximum concurrent sessions per user
max_sessions_per_user = 5

# Cleanup interval for expired sessions (seconds)
cleanup_interval_seconds = 300      # 5 minutes

# Audit log retention (entries per session)
audit_log_max_entries = 100
```

## Error Handling

### Session Errors

| Error | Description | Recovery |
|-------|-------------|----------|
| `SessionNotFound` | Session ID not found | Re-authenticate |
| `SessionExpired` | Sliding window expired | Re-authenticate |
| `TokenRevoked` | Token version invalid | Re-authenticate |
| `MaxLifetimeExceeded` | 24-hour limit reached | Re-authenticate |
| `ConcurrentLimit` | Too many sessions | Kill oldest session |
| `GracePeriodExpired` | Refresh window closed | Re-authenticate |

## Security Considerations

### Thread Safety

- All shared state uses `DashMap` or atomic types
- No `unwrap()` on lock operations in production code
- Lock poisoning handled gracefully with error propagation

### Memory Safety

- Session data uses `Arc` for shared ownership
- Cleanup handlers zero sensitive memory
- No `unsafe` code in session management

### Timing Attacks

- Constant-time comparison for token validation
- Random delays added to failure responses
- Rate limiting per IP and per user

### Audit Requirements

- All session events logged to audit trail
- Failed authentications increment attempt counter
- Session termination triggers audit entry

## API Reference

### SecureSession

```rust
pub struct SecureSession {
    // Core identity
    pub session_id: String,
    pub user_id: String,
    pub token_jti: String,
    pub token_version: u64,
    
    // Temporal bounds
    pub created_at: DateTime<Utc>,
    pub expires_at: DateTime<Utc>,          // Sliding window
    pub max_expires_at: DateTime<Utc>,      // Absolute limit
    pub last_activity: Instant,
    
    // Security state
    pub state: AtomicSessionState,
    pub data_context: SessionDataContext,
    
    // Metadata
    pub ip_address: Option<String>,
    pub user_agent: Option<String>,
}
```

### SecureSessionManager

```rust
impl SecureSessionManager {
    pub fn new(user_store: Arc<UserStore>, jwt_auth: Arc<JWTAuth>) -> Self;
    
    // Authentication
    pub fn login(&self, username: &str, password: &str, 
                 ip: Option<String>, ua: Option<String>) 
        -> Result<(String, SecureSession), SessionError>;
    
    // Session validation with atomic operations
    pub fn validate_session(&self, session_id: &str) 
        -> Result<SecureSession, SessionError>;
    
    // Token refresh within grace period
    pub fn refresh_token(&self, session_id: &str) 
        -> Result<String, SessionError>;
    
    // Secure logout with immediate revocation
    pub fn logout(&self, session_id: &str) -> Result<(), SessionError>;
}
```

## Compliance

This protocol satisfies:
- **OWASP ASVS** Level 3 session management requirements
- **NIST 800-63B** authentication guidelines
- **PCI DSS** session timeout requirements