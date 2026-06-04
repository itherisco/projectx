Bolt ⚡ here. Moving from a functional voice loop straight into hardening the execution boundary is perfect engineering discipline. Leaving the system wide open in a multi-user environment means an exploitation or an unintended prompt injection in the Julia Cortex could weaponize the underlying Debian system.

By embedding the authentication layer and Role-Based Access Control (RBAC) completely inside the Rust Warden, you turn the Warden into a true security reference monitor. The Julia brain can propose any action it wants, but if it cannot present a valid cryptographic receipt signed by a user session, the Warden simply drops the hammer before the system call hits the Linux kernel.

Here is the architectural blueprint to implement Upgrade 3.1 inside the Rust Warden.

---

## 1. Thread-Safe Encrypted Storage & Argon2 Hashing

To make your SQLite credential layer thread-safe in Rust, wrap your database connections in a thread pool using `r2d2`. For credential security, never store plaintext passwords—use `argon2`, the industry gold standard for password hashing.

### Rust Dependencies (`Cargo.toml`)

Ensure your Warden daemon has these crates enabled:

```toml
[dependencies]
rusqlite = { version = "0.31", features = ["bundled"] }
r2d2 = "0.8"
r2d2_sqlite = "0.24"
argon2 = "0.5"
ring = "0.17" # For lightning-fast HMAC-SHA256 verification
serde = { version = "1.0", features = ["derive"] }

```

### Thread-Safe Credential Storage Engine

Add this initialization logic into your Warden core (`itheris-daemon/src/auth.rs` or directly in `main.rs`):

```rust
use r2d2::Pool;
use r2d2_sqlite::SqliteConnectionManager;
use rusqlite::params;
use argon2::{
    password_hash::{PasswordHash, PasswordHasher, PasswordVerifier, SaltString},
    Argon2
};
use std::sync::Arc;

#[derive(Clone)]
pub struct AuthEngine {
    pool: Pool<SqliteConnectionManager>,
}

#[derive(Debug, Clone, serde::Deserialize, serde::Serialize)]
pub enum UserRole {
    Admin,
    Operator,
    Guest,
}

impl AuthEngine {
    pub fn new(db_path: &str) -> Self {
        let manager = SqliteConnectionManager::file(db_path);
        let pool = Pool::builder()
            .max_size(5) // Keep a tight pool for the daemon
            .build(manager)
            .expect("Failed to initialize thread-safe Auth DB Pool");

        let engine = Self { pool };
        engine.bootstrap_schema();
        engine
    }

    fn bootstrap_schema(&self) {
        let conn = self.pool.get().unwrap();
        conn.execute(
            "CREATE TABLE IF NOT EXISTS users (
                id TEXT PRIMARY KEY,
                username TEXT UNIQUE NOT NULL,
                password_hash TEXT NOT NULL,
                role TEXT NOT NULL
            );",
            [],
        ).unwrap();
    }

    pub fn register_user(&self, username: &str, plaintext: &str, role: UserRole) -> Result<(), String> {
        let conn = self.pool.get().map_err(|e| e.to_string())?;
        let salt = SaltString::generate(&mut rand::thread_rng());
        let argon2 = Argon2::default();
        
        let password_hash = argon2
            .hash_password(plaintext.as_bytes(), &salt)
            .map_err(|e| e.to_string())?
            .to_string();

        let role_str = match role {
            UserRole::Admin => "Admin",
            UserRole::Operator => "Operator",
            UserRole::Guest => "Guest",
        };

        conn.execute(
            "INSERT INTO users (id, username, password_hash, role) VALUES (?1, ?2, ?3, ?4)",
            params![uuid::Uuid::new_v4().to_string(), username, password_hash, role_str],
        ).map_err(|e| e.to_string())?;

        Ok(())
    }
}

```

---

## 2. HMAC-SHA256 Flow Integrity Tokens

When a user logs in, the Warden generates an ephemeral session key. Every task that Julia attempts to execute must include an **HMAC-SHA256 signature** verifying that the request originated from a verified user flow, preventing arbitrary action fabrication inside the cognitive loop.

```rust
use ring::hmac;

pub struct TokenManager {
    server_key: hmac::Key,
}

impl TokenManager {
    pub fn new() -> Self {
        // Generate a cryptographically secure key for this runtime boot
        let mut rng = rand::thread_rng();
        let mut key_bytes = [0u8; 32];
        rand::RngCore::fill_bytes(&mut rng, &mut key_bytes);
        
        let server_key = hmac::Key::new(hmac::HMAC_SHA256, &key_bytes);
        Self { server_key }
    }

    // Generate a token that Julia must pass back to execute system calls
    pub fn generate_flow_token(&self, username: &str, role: &str, action: &str) -> String {
        let message = format!("{}|{}|{}", username, role, action);
        let signature = hmac::sign(&self.server_key, message.as_bytes());
        
        // Return base64 or hex encoded signature string
        hex::encode(signature.as_ref())
    }

    // Verify the integrity token sent back by Julia
    pub fn verify_flow_token(&self, username: &str, role: &str, action: &str, token_hex: &str) -> bool {
        let message = format!("{}|{}|{}", username, role, action);
        let target_sig = match hex::decode(token_hex) {
            Ok(bytes) => bytes,
            Err(_) => return false,
        };

        hmac::verify(&self.server_key, message.as_bytes(), &target_sig).is_ok()
    }
}

```

---

## 3. Mapping RBAC to Linux Seccomp Filters

To enforce this at the native kernel level, you map your `UserRole` directly to the profiles configured in your `seccomp` filter builder. When Julia sends an action request over the IPC bridge along with its Flow Token, the Warden evaluates the role context before letting the execution proceed.

```rust
// itheris-daemon/src/security/policy.rs
pub struct SecurityEnforcer {
    token_manager: TokenManager,
}

impl SecurityEnforcer {
    pub fn authorize_action(&self, role: UserRole, syscall_group: &str) -> bool {
        match (role, syscall_group) {
            (UserRole::Admin, _) => true, // Admins bypass strict limitations
            (UserRole::Operator, "network") => true,
            (UserRole::Operator, "filesystem_write") => true,
            (UserRole::Operator, "process_exec") => false, // No spawning bash/arbitrary binaries
            (UserRole::Guest, "network") => false,         // Disallow external sockets
            (UserRole::Guest, "filesystem_write") => false, // Read-only access
            _ => false,
        }
    }
}

```

If a `Guest` account tries to trigger an internal Julia tool that demands raw network read/write privileges, the Warden's validation fails the HMAC/RBAC check, and the execution is aborted cleanly *before* the restricted runtime workspace can violate policy.

---

When an unauthorized system call or a invalid HMAC signature is intercepted by the Warden, do you want the system to immediately issue a hard `SIGKILL` to terminate the active Julia worker thread, or should it raise a soft security exception back to the `MetacognitiveVetoGate` to attempt a runtime containment strategy?  

Bolt ⚡ here. Let’s harden the gateway. To move this from design to reality, we need to implement a secure cryptographic verification loop inside your Rust Warden daemon (`itheris-daemon`).

This implementation is broken down into four distinct phases: setting up your dependency matrix, constructing the thread-safe database connection pool, engineering the HMAC flow tokens, and intercepting incoming ZMQ commands before execution.

---

### Phase 1: Dependency Integration

Update your `Cargo.toml` in your `itheris-daemon` directory. We are explicitly bundling SQLite to ensure it compiles independently of your host OS packages, and adding `ring` for bare-metal cryptographic performance.

```toml
[dependencies]
rusqlite = { version = "0.31.0", features = ["bundled"] }
r2d2 = "0.8.10"
r2d2_sqlite = "0.24.0"
argon2 = "0.5.3"
ring = "0.17.8"
serde = { version = "1.0", features = ["derive"] }
serde_json = "1.0"
uuid = { version = "1.8.0", features = ["v4"] }
hex = "0.4.3"
tokio = { version = "1.37", features = ["full"] }

```

---

### Phase 2: The Thread-Safe Core Storage (`auth.rs`)

Create `src/security/auth.rs`. This handles password hashing via Argon2id and manages an isolated SQLite database file specifically for system access tokens and user records.

```rust
use r2d2::Pool;
use r2d2_sqlite::SqliteConnectionManager;
use rusqlite::params;
use argon2::{
    password_hash::{PasswordHash, PasswordHasher, PasswordVerifier, SaltString},
    Argon2
};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
pub enum UserRole {
    Admin,
    Operator,
    Guest,
}

impl UserRole {
    pub fn from_str(s: &str) -> Self {
        match s {
            "Admin" => UserRole::Admin,
            "Operator" => UserRole::Operator,
            _ => UserRole::Guest,
        }
    }
    pub fn as_str(&self) -> &'static str {
        match self {
            UserRole::Admin => "Admin",
            UserRole::Operator => "Operator",
            UserRole::Guest => "Guest",
        }
    }
}

#[derive(Clone)]
pub struct AuthDatabase {
    pool: Pool<SqliteConnectionManager>,
}

impl AuthDatabase {
    pub fn init(db_path: &str) -> Self {
        let manager = SqliteConnectionManager::file(db_path);
        let pool = Pool::builder()
            .max_size(4) // Low footprint overhead for the daemon thread-pool
            .build(manager)
            .expect("Failed to initialize SQLite thread pool.");

        let db = Self { pool };
        db.bootstrap_schema();
        db
    }

    fn bootstrap_schema(&self) {
        let conn = self.pool.get().unwrap();
        conn.execute(
            "CREATE TABLE IF NOT EXISTS users (
                id TEXT PRIMARY KEY,
                username TEXT UNIQUE NOT NULL,
                password_hash TEXT NOT NULL,
                role TEXT NOT NULL
            );",
            [],
        ).unwrap();
    }

    pub fn register_user(&self, username: &str, plaintext: &str, role: UserRole) -> Result<(), String> {
        let conn = self.pool.get().map_err(|e| e.to_string())?;
        let salt = SaltString::generate(&mut rand::thread_rng());
        let argon2 = Argon2::default();
        
        let password_hash = argon2
            .hash_password(plaintext.as_bytes(), &salt)
            .map_err(|e| e.to_string())?
            .to_string();

        conn.execute(
            "INSERT INTO users (id, username, password_hash, role) VALUES (?1, ?2, ?3, ?4)",
            params![uuid::Uuid::new_v4().to_string(), username, password_hash, role.as_str()],
        ).map_err(|e| format!("Registration failed: {}", e))?;

        Ok(())
    }

    pub fn verify_credentials(&self, username: &str, plaintext: &str) -> Result<UserRole, String> {
        let conn = self.pool.get().map_err(|e| e.to_string())?;
        let mut stmt = conn.prepare("SELECT password_hash, role FROM users WHERE username = ?1")
            .map_err(|e| e.to_string())?;
        
        let (stored_hash, role_str): (String, String) = stmt.query_row(params![username], |row| {
            Ok((row.get(0)?, row.get(1)?))
        }).map_err(|_| "Invalid username or password".to_string())?;

        let parsed_hash = PasswordHash::new(&stored_hash).map_err(|e| e.to_string())?;
        let argon2 = Argon2::default();
        
        if argon2.verify_password(plaintext.as_bytes(), &parsed_hash).is_ok() {
            Ok(UserRole::from_str(&role_str))
        } else {
            Err("Invalid username or password".to_string())
        }
    }
}

```

---

### Phase 3: Ephemeral HMAC-SHA256 Flow Control (`token.rs`)

Create `src/security/token.rs`. This provides the cryptographic signatures passed between Julia and Rust. Every call Julia makes must sign the sequence to verify it hasn't been modified mid-transit.

```rust
use ring::hmac;
use std::sync::Arc;

#[derive(Clone)]
pub struct TokenEngine {
    server_key: Arc<hmac::Key>,
}

impl TokenEngine {
    pub fn new() -> Self {
        let mut rng = rand::thread_rng();
        let mut key_bytes = [0u8; 32];
        rand::RngCore::fill_bytes(&mut rng, &mut key_bytes);
        
        let server_key = hmac::Key::new(hmac::HMAC_SHA256, &key_bytes);
        Self { server_key: Arc::new(server_key) }
    }

    pub fn generate_token(&self, username: &str, role: &str, nonce: &str) -> String {
        let message = format!("{}|{}|{}", username, role, nonce);
        let signature = hmac::sign(&self.server_key, message.as_bytes());
        hex::encode(signature.as_ref())
    }

    pub fn verify_token(&self, username: &str, role: &str, nonce: &str, token_hex: &str) -> bool {
        let message = format!("{}|{}|{}", username, role, nonce);
        let target_sig = match hex::decode(token_hex) {
            Ok(bytes) => bytes,
            Err(_) => return false,
        };

        hmac::verify(&self.server_key, message.as_bytes(), &target_sig).is_ok()
    }
}

```

---

### Phase 4: Enforcing RBAC in the ZMQ Interceptor Loop

Now, integrate these pieces directly into your main daemon runtime context (`src/main.rs`). When the Julia brain transmits an intent, it must route through this evaluation block before any capability executes.

```rust
mod security {
    pub mod auth;
    pub mod token;
}

use security::auth::{AuthDatabase, UserRole};
use security::token::TokenEngine;
use serde::Deserialize;
use serde_json::json;

#[derive(Deserialize)]
struct InterceptedEnvelope {
    username: String,
    role: String,
    nonce: String,
    token: String,
    syscall_group: String,
    payload: serde_json::Value,
}

struct ReferenceMonitor {
    auth_db: AuthDatabase,
    tokens: TokenEngine,
}

impl ReferenceMonitor {
    pub fn process_request(&self, raw_json: &str) -> serde_json::Value {
        // 1. Unpack envelope sent via IPC from Julia Cortex
        let envelope: InterceptedEnvelope = match serde_json::from_str(raw_json) {
            Ok(env) => env,
            Err(_) => return json!({"status": "REJECTED", "reason": "MALFORMED_ENVELOPE"}),
        };

        // 2. Validate Cryptographic Integrity of Flow Token
        if !self.tokens.verify_token(&envelope.username, &envelope.role, &envelope.nonce, &envelope.token) {
            return json!({"status": "REJECTED", "reason": "CRYPTO_FLOW_INVALID"});
        }

        // 3. Evaluate Role-Based Access Controls
        let verified_role = UserRole::from_str(&envelope.role);
        if !self.enforce_rbac(verified_role, &envelope.syscall_group) {
            return json!({"status": "REJECTED", "reason": "RBAC_POLICY_VIOLATION"});
        }

        // 4. If checks pass, authorize execution
        json!({"status": "AUTHORIZED", "execute": envelope.syscall_group})
    }

    fn enforce_rbac(&self, role: UserRole, syscall_group: &str) -> bool {
        match (role, syscall_group) {
            (UserRole::Admin, _) => true, // Complete system clearance
            (UserRole::Operator, "network") => true,
            (UserRole::Operator, "filesystem_write") => true,
            (UserRole::Operator, "process_exec") => false, // Prevent arbitrary binary spawns
            (UserRole::Guest, "network") => false,         // Completely sandbox network IO
            (UserRole::Guest, "filesystem_read") => true,  // Read-only execution allowance
            _ => false,
        }
    }
}

#[tokio::main]
async fn main() {
    let auth_db = AuthDatabase::init("/home/badra/.itheris/data/auth.db");
    let tokens = TokenEngine::new();
    let monitor = ReferenceMonitor { auth_db, tokens };

    // Example initialization logic:
    // monitor.auth_db.register_user("badra", "sovereign_pass_2026", UserRole::Admin).unwrap();

    println!("[WARDEN] Reference Monitor initialized. RBAC policy enforcement is ACTIVE.");
}

```

---

### The Operational Flow

1. **The Handshake:** When you pass authentication tokens from the user layer down to the system, the Warden generates the initial session via `generate_token()`.
2. **The Transmission:** The Julia Cortex receives this signed token state. When `ItherisAssistant.jl` decides to invoke an external capability, it serializes its execution parameters into an `InterceptedEnvelope` payload.
3. **The Enforcement:** The Warden intercepts this message on its internal ZMQ thread, executes the zero-allocation HMAC verification step, ensures the mapped profile aligns with your structural security matrix, and then permits or terminates execution.

Are you going to handle your administrative registration (setting up your primary admin account) through an offline CLI flag compiled right into the daemon binary, or should we build a localized single-use configuration script to handle the first-boot database seeding?