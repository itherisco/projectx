//! # Role-Based Access Control (RBAC) - Thread-Safe SQLite Implementation
//!
//! Provides flexible RBAC system with:
//! - Multiple roles per user
//! - Fine-grained permissions
//! - Hierarchical role inheritance (via wildcard permissions)
//! - Thread-safe database access using WAL mode
//! - Efficient permission caching with TTL
//!
//! # Database Schema
//!
//! ```sql
//! CREATE TABLE roles (
//!     id TEXT PRIMARY KEY,
//!     name TEXT UNIQUE NOT NULL,
//!     description TEXT,
//!     is_system INTEGER DEFAULT 0,
//!     created_at TEXT NOT NULL
//! );
//!
//! CREATE TABLE permissions (
//!     id TEXT PRIMARY KEY,
//!     name TEXT UNIQUE NOT NULL,
//!     resource TEXT NOT NULL,
//!     action TEXT NOT NULL,
//!     description TEXT
//! );
//!
//! CREATE TABLE role_permissions (
//!     role_id TEXT NOT NULL,
//!     permission_id TEXT NOT NULL,
//!     granted_at TEXT NOT NULL,
//!     PRIMARY KEY (role_id, permission_id),
//!     FOREIGN KEY (role_id) REFERENCES roles(id) ON DELETE CASCADE,
//!     FOREIGN KEY (permission_id) REFERENCES permissions(id) ON DELETE CASCADE
//! );
//!
//! CREATE TABLE user_roles (
//!     user_id TEXT NOT NULL,
//!     role_id TEXT NOT NULL,
//!     assigned_at TEXT NOT NULL,
//!     assigned_by TEXT,
//!     expires_at TEXT,
//!     PRIMARY KEY (user_id, role_id),
//!     FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE,
//!     FOREIGN KEY (role_id) REFERENCES roles(id) ON DELETE CASCADE
//! );
//! ```

use chrono::{DateTime, Utc};
use dashmap::DashMap;
use rusqlite::{params, Connection, OptionalExtension, Result as SqlResult};
use serde::{Deserialize, Serialize};
use std::time::{Duration, Instant};

const CACHE_TTL_SECS: u64 = 300; // 5 minutes cache TTL

/// Permission representation (resource:action format)
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Hash)]
pub struct Permission {
    pub id: String,
    pub name: String,
    pub resource: String,
    pub action: String,
    pub description: Option<String>,
}

impl Permission {
    pub fn new(resource: impl AsRef<str>, action: impl AsRef<str>) -> Self {
        Self {
            id: format!("{}:{}", resource.as_ref(), action.as_ref()),
            name: format!("{}:{}", resource.as_ref(), action.as_ref()),
            resource: resource.as_ref().to_string(),
            action: action.as_ref().to_string(),
            description: None,
        }
    }
}

/// Role with permissions
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Role {
    pub id: String,
    pub name: String,
    pub description: Option<String>,
    pub is_system: bool,
    pub created_at: DateTime<Utc>,
    pub permissions: Vec<Permission>,
}

impl Role {
    pub fn new(name: impl AsRef<str>, description: Option<String>) -> Self {
        Self {
            id: uuid::Uuid::new_v4().to_string(),
            name: name.as_ref().to_string(),
            description,
            is_system: false,
            created_at: Utc::now(),
            permissions: vec![],
        }
    }
}

/// RBAC error types
#[derive(Debug, thiserror::Error)]
pub enum RbacError {
    #[error("Database error: {0}")]
    Database(#[from] rusqlite::Error),

    #[error("Role not found: {0}")]
    RoleNotFound(String),

    #[error("Permission not found: {0}")]
    PermissionNotFound(String),

    #[error("User already has role: {0}")]
    UserAlreadyHasRole(String),

    #[error("User does not have role: {0}")]
    UserDoesNotHaveRole(String),

    #[error("Cannot delete system role: {0}")]
    CannotDeleteSystemRole(String),

    #[error("IO error: {0}")]
    Io(#[from] std::io::Error),

    #[error("Serialization error: {0}")]
    Serialization(#[from] serde_json::Error),
}

/// Cached user permissions with expiration
#[derive(Debug, Clone)]
struct CachedPermissions {
    permissions: Vec<Permission>,
    expires_at: Instant,
}

/// RBAC manager with SQLite backend and in-memory cache
pub struct RbacManager {
    db_path: std::path::PathBuf,
    cache: DashMap<String, CachedPermissions>, // user_id -> cached permissions
}

impl RbacManager {
    /// Create new RBAC manager with thread-safe database connection
    pub fn new(data_dir: impl Into<std::path::PathBuf>) -> Result<Self, RbacError> {
        let data_dir = data_dir.into();
        std::fs::create_dir_all(&data_dir)?;

        let db_path = data_dir.join("rbac.db");
        let conn = Connection::open(&db_path)?;

        // Enable WAL mode for concurrent read access
        conn.execute_batch("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA busy_timeout = 5000;")?;

        let manager = Self {
            db_path,
            cache: DashMap::new(),
        };

        manager.init_tables()?;

        // Create default roles
        manager.ensure_default_roles()?;

        Ok(manager)
    }

    /// Get fresh database connection for each operation (thread-safe)
    fn get_conn(&self) -> SqlResult<Connection> {
        let conn = Connection::open(&self.db_path)?;
        conn.execute_batch("PRAGMA journal_mode = WAL; PRAGMA busy_timeout = 5000;")?;
        Ok(conn)
    }

    /// Initialize database tables
    fn init_tables(&self) -> SqlResult<()> {
        let conn = self.get_conn()?;

        conn.execute(
            "CREATE TABLE IF NOT EXISTS roles (
                id TEXT PRIMARY KEY,
                name TEXT UNIQUE NOT NULL,
                description TEXT,
                is_system INTEGER DEFAULT 0,
                created_at TEXT NOT NULL
            )",
            [],
        )?;

        conn.execute(
            "CREATE TABLE IF NOT EXISTS permissions (
                id TEXT PRIMARY KEY,
                name TEXT UNIQUE NOT NULL,
                resource TEXT NOT NULL,
                action TEXT NOT NULL,
                description TEXT
            )",
            [],
        )?;

        conn.execute(
            "CREATE TABLE IF NOT EXISTS role_permissions (
                role_id TEXT NOT NULL,
                permission_id TEXT NOT NULL,
                granted_at TEXT NOT NULL,
                PRIMARY KEY (role_id, permission_id) ON CONFLICT IGNORE
            )",
            [],
        )?;

        conn.execute(
            "CREATE TABLE IF NOT EXISTS user_roles (
                user_id TEXT NOT NULL,
                role_id TEXT NOT NULL,
                assigned_at TEXT NOT NULL,
                assigned_by TEXT,
                expires_at TEXT,
                PRIMARY KEY (user_id, role_id) ON CONFLICT IGNORE
            )",
            [],
        )?;

        conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_roles_name ON roles(name)",
            [],
        )?;

        conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_permissions_name ON permissions(name)",
            [],
        )?;

        conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_user_roles_user ON user_roles(user_id)",
            [],
        )?;

        conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_role_permissions_role ON role_permissions(role_id)",
            [],
        )?;

        Ok(())
    }

    /// Ensure default roles exist
    fn ensure_default_roles(&self) -> Result<(), RbacError> {
        let conn = self.get_conn()?;
        let now = Utc::now();

        // Default roles
        let default_roles = vec![
            ("admin", "Full system access", true),
            ("user", "Standard user access", true),
            ("service", "Machine-to-machine access", true),
            ("readonly", "Read-only access", true),
        ];

        for (name, desc, is_system) in default_roles {
            conn.execute(
                "INSERT OR IGNORE INTO roles (id, name, description, is_system, created_at)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![
                    uuid::Uuid::new_v4().to_string(),
                    name,
                    desc,
                    if is_system { 1 } else { 0 },
                    now.to_rfc3339()
                ],
            )?;
        }

        // Create default permissions
        let default_permissions: Vec<(&str, &str)> = vec![
            ("user", "read"),
            ("user", "write"),
            ("user", "delete"),
            ("session", "create"),
            ("session", "read"),
            ("session", "refresh"),
            ("session", "logout"),
            ("admin", "*"),
            ("system", "execute"),
            ("system", "configure"),
            ("config", "read"),
            ("config", "write"),
        ];

        for (resource, action) in default_permissions {
            conn.execute(
                "INSERT OR IGNORE INTO permissions (id, name, resource, action, description)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![
                    format!("{}:{}", resource, action),
                    format!("{}:{}", resource, action),
                    resource,
                    action,
                    format!("{} permission for {}", action, resource)
                ],
            )?;
        }

        // Assign admin role full permissions (wildcard)
        self.assign_role_permissions(&conn, "admin", &["*:read", "*:write", "*:delete", "*:*"])?;

        // Assign user role standard permissions
        self.assign_role_permissions(&conn, "user", &["user:read", "user:write", "session:create", "session:read", "session:refresh", "session:logout"])?;

        // Assign readonly role read-only permissions
        self.assign_role_permissions(&conn, "readonly", &["user:read", "session:read"])?;

        // Assign service role limited permissions
        self.assign_role_permissions(&conn, "service", &["session:create", "session:refresh"])?;

        Ok(())
    }

    /// Assign permissions to a role (internal helper with connection)
    fn assign_role_permissions(
        &self,
        conn: &Connection,
        role_name: &str,
        permissions: &[&str],
    ) -> Result<(), RbacError> {
        let role: Option<(String,)> = conn
            .query_row("SELECT id FROM roles WHERE name = ?", params![role_name], |row| {
                Ok((row.get(0)?,))
            })
            .optional()?;

        let role_id = match role {
            Some((id,)) => id,
            None => return Err(RbacError::RoleNotFound(role_name.to_string())),
        };

        let now = Utc::now();

        for perm in permissions {
            // Ensure the permission exists
            conn.execute(
                "INSERT OR IGNORE INTO permissions (id, name, resource, action, description)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![
                    perm,
                    perm,
                    perm.split(':').next().unwrap_or(perm),
                    perm.split(':').nth(1).unwrap_or("*"),
                    format!("Permission: {}", perm)
                ],
            )?;

            conn.execute(
                "INSERT OR IGNORE INTO role_permissions (role_id, permission_id, granted_at)
                 VALUES (?1, ?2, ?3)",
                params![role_id, perm, now.to_rfc3339()],
            )?;
        }

        Ok(())
    }

    /// Create a new role
    pub fn create_role(
        &self,
        name: impl AsRef<str>,
        description: Option<String>,
    ) -> Result<Role, RbacError> {
        let name = name.as_ref();
        let conn = self.get_conn()?;
        let role = Role::new(name, description.clone());

        conn.execute(
            "INSERT INTO roles (id, name, description, is_system, created_at)
             VALUES (?1, ?2, ?3, 0, ?4)",
            params![role.id, role.name, description, role.created_at.to_rfc3339()],
        )?;

        // Clear cache (role changes affect permissions)
        self.cache.clear();

        Ok(role)
    }

    /// Create a new permission
    pub fn create_permission(
        &self,
        resource: impl AsRef<str>,
        action: impl AsRef<str>,
        description: Option<String>,
    ) -> Result<Permission, RbacError> {
        let resource = resource.as_ref();
        let action = action.as_ref();
        let id = format!("{}:{}", resource, action);
        let conn = self.get_conn()?;

        let perm = Permission {
            id: id.clone(),
            name: id.clone(),
            resource: resource.to_string(),
            action: action.to_string(),
            description,
        };

        conn.execute(
            "INSERT OR IGNORE INTO permissions (id, name, resource, action, description)
             VALUES (?1, ?2, ?3, ?4, ?5)",
            params![
                perm.id,
                perm.name,
                perm.resource,
                perm.action,
                perm.description
            ],
        )?;

        Ok(perm)
    }

    /// Get role by name
    pub fn get_role(&self, name: impl AsRef<str>) -> Result<Option<Role>, RbacError> {
        let name = name.as_ref();
        let conn = self.get_conn()?;

        let role = conn
            .query_row(
                "SELECT id, name, description, is_system, created_at FROM roles WHERE name = ?",
                params![name],
                |row| {
                    Ok(Role {
                        id: row.get(0)?,
                        name: row.get(1)?,
                        description: row.get(2)?,
                        is_system: row.get::<_, i32>(3)? != 0,
                        created_at: chrono::DateTime::parse_from_rfc3339(&row.get::<_, String>(4)?)
                            .map(|dt| dt.with_timezone(&Utc))
                            .unwrap_or_else(|_| Utc::now()),
                        permissions: vec![],
                    })
                },
            )
            .optional()?;

        Ok(role)
    }

    /// Get all permissions for a role
    pub fn get_role_permissions(&self, role_name: impl AsRef<str>) -> Result<Vec<Permission>, RbacError> {
        let role_name = role_name.as_ref();
        let conn = self.get_conn()?;

        let permissions = conn
            .prepare(
                "SELECT p.id, p.name, p.resource, p.action, p.description
                 FROM permissions p
                 JOIN role_permissions rp ON p.id = rp.permission_id
                 JOIN roles r ON rp.role_id = r.id
                 WHERE r.name = ?",
            )?
            .query_map(params![role_name], |row| {
                Ok(Permission {
                    id: row.get(0)?,
                    name: row.get(1)?,
                    resource: row.get(2)?,
                    action: row.get(3)?,
                    description: row.get(4)?,
                })
            })?
            .filter_map(|p| p.ok())
            .collect();

        Ok(permissions)
    }

    /// Assign a role to a user
    pub fn assign_role_to_user(
        &self,
        user_id: impl AsRef<str>,
        role_name: impl AsRef<str>,
        assigned_by: Option<&str>,
    ) -> Result<(), RbacError> {
        let user_id = user_id.as_ref();
        let role_name = role_name.as_ref();
        let conn = self.get_conn()?;
        let now = Utc::now();

        let role: Option<(String,)> = conn
            .query_row("SELECT id FROM roles WHERE name = ?", params![role_name], |row| {
                Ok((row.get(0)?,))
            })
            .optional()?;

        let role_id = match role {
            Some((id,)) => id,
            None => return Err(RbacError::RoleNotFound(role_name.to_string())),
        };

        conn.execute(
            "INSERT OR IGNORE INTO user_roles (user_id, role_id, assigned_at, assigned_by)
             VALUES (?1, ?2, ?3, ?4)",
            params![user_id, role_id, now.to_rfc3339(), assigned_by],
        )?;

        // Clear user's cached permissions
        self.cache.remove(user_id);

        Ok(())
    }

    /// Remove a role from a user
    pub fn remove_role_from_user(
        &self,
        user_id: impl AsRef<str>,
        role_name: impl AsRef<str>,
    ) -> Result<bool, RbacError> {
        let user_id = user_id.as_ref();
        let conn = self.get_conn()?;

        let deleted = conn.execute(
            "DELETE FROM user_roles WHERE user_id = ?1 AND role_id = 
             (SELECT id FROM roles WHERE name = ?2)",
            params![user_id, role_name.as_ref()],
        )?;

        // Clear cache
        self.cache.remove(user_id);

        Ok(deleted > 0)
    }

    /// Get all roles for a user (with caching)
    pub fn get_user_permissions(&self, user_id: impl AsRef<str>) -> Result<Vec<Permission>, RbacError> {
        let user_id = user_id.as_ref().to_string();

        // Check cache first
        if let Some(cached) = self.cache.get(&user_id) {
            if cached.expires_at.elapsed() < Duration::from_secs(CACHE_TTL_SECS) {
                return Ok(cached.permissions.clone());
            }
            self.cache.remove(&user_id);
        }

        let conn = self.get_conn()?;

        let permissions: Vec<Permission> = conn
            .prepare(
                "SELECT DISTINCT p.id, p.name, p.resource, p.action, p.description
                 FROM permissions p
                 JOIN role_permissions rp ON p.id = rp.permission_id
                 JOIN user_roles ur ON rp.role_id = ur.role_id
                 WHERE ur.user_id = ?1
                 AND (ur.expires_at IS NULL OR ur.expires_at > ?2)",
            )?
            .query_map(
                params![user_id, Utc::now().to_rfc3339()],
                |row| {
                    Ok(Permission {
                        id: row.get(0)?,
                        name: row.get(1)?,
                        resource: row.get(2)?,
                        action: row.get(3)?,
                        description: row.get(4)?,
                    })
                },
            )?
            .filter_map(|p| p.ok())
            .collect();

        // Cache the result
        self.cache.insert(
            user_id,
            CachedPermissions {
                permissions: permissions.clone(),
                expires_at: Instant::now() + Duration::from_secs(CACHE_TTL_SECS),
            },
        );

        Ok(permissions)
    }

    /// Check if user has a specific permission (supports wildcards)
    pub fn has_permission(
        &self,
        user_id: impl AsRef<str>,
        resource: impl AsRef<str>,
        action: impl AsRef<str>,
    ) -> Result<bool, RbacError> {
        let permissions = self.get_user_permissions(&user_id)?;

        for perm in &permissions {
            // Check for wildcard permissions (action = "*")
            if perm.action == "*" && perm.resource == "*" {
                return Ok(true);
            }
            if perm.action == "*" && perm.resource == "*" {
                return Ok(true);
            }
            if perm.resource == "*" && perm.action == action.as_ref() {
                return Ok(true);
            }
            if perm.action == "*" && perm.resource == resource.as_ref() {
                return Ok(true);
            }
            if perm.resource == resource.as_ref() && perm.action == action.as_ref() {
                return Ok(true);
            }
        }

        Ok(false)
    }

    /// Check if user has any role from a list
    pub fn has_any_role(&self, user_id: impl AsRef<str>, roles: &[&str]) -> Result<bool, RbacError> {
        let user_id = user_id.as_ref();
        let conn = self.get_conn()?;

        let placeholders: String = roles.iter().map(|_| "?").collect::<Vec<_>>().join(",");
        let sql = format!(
            "SELECT COUNT(*) > 0 FROM user_roles ur
             JOIN roles r ON ur.role_id = r.id
             WHERE ur.user_id = ?1 AND r.name IN ({})",
            placeholders
        );

        let mut stmt = conn.prepare(&sql)?;
        let mut params: Vec<String> = vec![user_id.to_string()];
        for r in roles {
            params.push(r.to_string());
        }

        let has_role: bool = stmt
            .query_row(rusqlite::params_from_iter(&params), |row| row.get::<_, i64>(0))
            .map(|count| count > 0)
            .unwrap_or(false);

        Ok(has_role)
    }

    /// Delete a permission
    pub fn delete_permission(&self, permission_name: impl AsRef<str>) -> Result<bool, RbacError> {
        let conn = self.get_conn()?;

        let deleted = conn.execute(
            "DELETE FROM permissions WHERE name = ?",
            params![permission_name.as_ref()],
        )?;

        self.cache.clear();
        Ok(deleted > 0)
    }

    /// Delete a role (if not system role)
    pub fn delete_role(&self, role_name: impl AsRef<str>) -> Result<bool, RbacError> {
        let role_name = role_name.as_ref();
        let conn = self.get_conn()?;

        // Check if system role
        let is_system: bool = conn
            .query_row(
                "SELECT is_system FROM roles WHERE name = ?",
                params![role_name],
                |row| row.get(0),
            )
            .optional()?
            .map(|v: i32| v != 0)
            .unwrap_or(false);

        if is_system {
            return Err(RbacError::CannotDeleteSystemRole(role_name.to_string()));
        }

        let deleted = conn.execute(
            "DELETE FROM roles WHERE name = ?",
            params![role_name],
        )?;

        self.cache.clear();
        Ok(deleted > 0)
    }

    /// List all roles
    pub fn list_roles(&self) -> Result<Vec<Role>, RbacError> {
        let conn = self.get_conn()?;

        let roles = conn
            .prepare("SELECT id, name, description, is_system, created_at FROM roles")?
            .query_map([], |row| {
                Ok(Role {
                    id: row.get(0)?,
                    name: row.get(1)?,
                    description: row.get(2)?,
                    is_system: row.get::<_, i32>(3)? != 0,
                    created_at: chrono::DateTime::parse_from_rfc3339(&row.get::<_, String>(4)?)
                        .map(|dt| dt.with_timezone(&Utc))
                        .unwrap_or_else(|_| Utc::now()),
                    permissions: vec![],
                })
            })?
            .filter_map(|r| r.ok())
            .collect();

        Ok(roles)
    }

    /// List all permissions
    pub fn list_permissions(&self) -> Result<Vec<Permission>, RbacError> {
        let conn = self.get_conn()?;

        let permissions = conn
            .prepare("SELECT id, name, resource, action, description FROM permissions")?
            .query_map([], |row| {
                Ok(Permission {
                    id: row.get(0)?,
                    name: row.get(1)?,
                    resource: row.get(2)?,
                    action: row.get(3)?,
                    description: row.get(4)?,
                })
            })?
            .filter_map(|p| p.ok())
            .collect();

        Ok(permissions)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn create_test_manager() -> (RbacManager, tempfile::TempDir) {
        let temp_dir = tempfile::TempDir::new().unwrap();
        let manager = RbacManager::new(temp_dir.path()).unwrap();
        (manager, temp_dir)
    }

    #[test]
    fn test_default_roles_exist() {
        let (manager, _temp) = create_test_manager();

        let admin_role = manager.get_role("admin").unwrap();
        assert!(admin_role.is_some());

        let user_role = manager.get_role("user").unwrap();
        assert!(user_role.is_some());
    }

    #[test]
    fn test_create_role() {
        let (manager, _temp) = create_test_manager();

        let role = manager.create_role("test_role", Some("Test role".to_string())).unwrap();
        assert_eq!(role.name, "test_role");

        let retrieved = manager.get_role("test_role").unwrap();
        assert!(retrieved.is_some());
    }

    #[test]
    fn test_create_permission() {
        let (manager, _temp) = create_test_manager();

        let perm = manager.create_permission("test", "read", Some("Test read".to_string())).unwrap();
        assert_eq!(perm.resource, "test");
        assert_eq!(perm.action, "read");
    }

    #[test]
    fn test_user_permissions() {
        let (manager, _temp) = create_test_manager();

        // Create a test user
        manager.assign_role_to_user("test-user-123", "user", None).unwrap();

        let permissions = manager.get_user_permissions("test-user-123").unwrap();
        assert!(!permissions.is_empty());

        // Check specific permission
        assert!(manager.has_permission("test-user-123", "user", "read").unwrap());
        assert!(manager.has_permission("test-user-123", "session", "create").unwrap());
    }

    #[test]
    fn test_admin_has_all_permissions() {
        let (manager, _temp) = create_test_manager();

        manager.assign_role_to_user("admin-user-456", "admin", None).unwrap();

        // Admin should have wildcard permissions
        assert!(manager.has_permission("admin-user-456", "user", "delete").unwrap());
        assert!(manager.has_permission("admin-user-456", "any", "action").unwrap());
    }
}