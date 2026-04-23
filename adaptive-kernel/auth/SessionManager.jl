"""
SessionManager — User authentication and session management for Itheris

Provides JWT-based authentication, multi-user support, user profiles,
and preference storage with SQLite backend.
"""

module SessionManager

using Dates
using UUIDs
using SHA
using Base64
using JSON
using SQLite
using Logging

export
    # Types
    User, Session, UserProfile, UserPreferences,
    AuthResult, SessionToken,
    # Authentication
    authenticate_user!, register_user!, verify_password,
    # Sessions
    create_session!, validate_session!, revoke_session!, get_active_sessions,
    # Profiles
    get_user_profile, update_profile!, get_preferences, update_preferences!,
    # Database
    init_auth_database!, AuthDatabase

# ============================================================================
# CONFIGURATION
# ============================================================================

const JWT_SECRET = get(ENV, "ITHERIS_JWT_SECRET", "itheris-dev-secret-change-in-production")
const SESSION_DURATION_HOURS = 24
const MAX_ACTIVE_SESSIONS = 5
const BCRYPT_COST = 12

# ============================================================================
# DATA STRUCTURES
# ============================================================================

"""
    User — Core user account structure
"""
struct User
    id::UUID
    username::String
    email::String
    hashed_password::String
    trust_level::Symbol
    created_at::DateTime
    last_login::Union{DateTime,Nothing}
    is_active::Bool
    two_factor_enabled::Bool
end

"""
    UserProfile — Extended user information
"""
struct UserProfile
    user_id::UUID
    display_name::String
    avatar_url::Union{String,Nothing}
    timezone::String
    locale::String
    bio::String
    metadata::Dict{String,Any}
end

"""
    UserPreferences — User-specific settings
"""
struct UserPreferences
    user_id::UUID
    voice_enabled::Bool
    voice_speed::Float64
    notification_settings::Dict{String,Bool}
    theme::String
    accessibility::Dict{String,Any}
    privacy_settings::Dict{String,Bool}
    ai_behavior::Dict{String,Any}
end

"""
    Session — Active session tracking
"""
struct Session
    id::UUID
    user_id::UUID
    token::String
    created_at::DateTime
    expires_at::DateTime
    last_activity::DateTime
    ip_address::String
    user_agent::String
    is_valid::Bool
end

"""
    SessionToken — JWT token wrapper
"""
struct SessionToken
    token::String
    expires_at::DateTime
    user_id::UUID
end

"""
    AuthResult — Result of authentication attempt
"""
struct AuthResult
    success::Bool
    user::Union{User,Nothing}
    session::Union{SessionToken,Nothing}
    error_message::String
end

"""
    AuthDatabase — SQLite database handle
"""
mutable struct AuthDatabase
    db::SQLite.DB
    path::String
end

# ============================================================================
# DATABASE INITIALIZATION
# ============================================================================

"""
    init_auth_database!(path::String="auth.db") -> AuthDatabase

Initialize SQLite database with required tables for user management.
"""
function init_auth_database!(path::String=joinpath(@__DIR__, "..", "persistence", "auth.db"))::AuthDatabase
    db = SQLite.DB(path)
    
    # Users table
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS users (
            id TEXT PRIMARY KEY,
            username TEXT UNIQUE NOT NULL,
            email TEXT UNIQUE NOT NULL,
            hashed_password TEXT NOT NULL,
            trust_level TEXT DEFAULT 'standard',
            created_at TEXT NOT NULL,
            last_login TEXT,
            is_active INTEGER DEFAULT 1,
            two_factor_enabled INTEGER DEFAULT 0
        )
    """)
    
    # Profiles table
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS user_profiles (
            user_id TEXT PRIMARY KEY,
            display_name TEXT,
            avatar_url TEXT,
            timezone TEXT DEFAULT 'UTC',
            locale TEXT DEFAULT 'en_US',
            bio TEXT,
            metadata TEXT,
            FOREIGN KEY (user_id) REFERENCES users(id)
        )
    """)
    
    # Preferences table
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS user_preferences (
            user_id TEXT PRIMARY KEY,
            voice_enabled INTEGER DEFAULT 1,
            voice_speed REAL DEFAULT 1.0,
            notification_settings TEXT,
            theme TEXT DEFAULT 'system',
            accessibility TEXT,
            privacy_settings TEXT,
            ai_behavior TEXT,
            FOREIGN KEY (user_id) REFERENCES users(id)
        )
    """)
    
    # Sessions table
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS sessions (
            id TEXT PRIMARY KEY,
            user_id TEXT NOT NULL,
            token TEXT UNIQUE NOT NULL,
            created_at TEXT NOT NULL,
            expires_at TEXT NOT NULL,
            last_activity TEXT NOT NULL,
            ip_address TEXT,
            user_agent TEXT,
            is_valid INTEGER DEFAULT 1,
            FOREIGN KEY (user_id) REFERENCES users(id)
        )
    """)
    
    # Audit log table
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS auth_audit_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            user_id TEXT,
            action TEXT NOT NULL,
            timestamp TEXT NOT NULL,
            ip_address TEXT,
            details TEXT
        )
    """)
    
    # Create indexes
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_sessions_user ON sessions(user_id)")
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_sessions_token ON sessions(token)")
    SQLite.execute(db, "CREATE INDEX IF NOT EXISTS idx_audit_user ON auth_audit_log(user_id)")
    
    @info "Auth database initialized" path=path
    return AuthDatabase(db, path)
end

# ============================================================================
# PASSWORD HASHING (Simple bcrypt-like)
"""
    hash_password(password::String) -> String

Hash password using PBKDF2 with SHA256.
"""
function hash_password(password::String)::String
    salt = rand(UInt8, 16)
    iterations = 10000 + BCRYPT_COST * 1000
    hash = pbkdf2_hmac_sha256(password, salt, iterations)
    
    # Format: $pbkdf2$iterations$salt$hash
    "\$pbkdf2\$$(iterations)\$$(base64encode(salt))\$$(base64encode(hash))"
end

"""
    verify_password(password::String, hashed::String) -> Bool

Verify password against stored hash.
"""
function verify_password(password::String, hashed::String)::Bool
    try
        parts = split(hashed, '\$')
        length(parts) == 5 || return false
        
        iterations = parse(Int, parts[3])
        salt = base64decode(parts[4])
        expected_hash = base64decode(parts[5])
        
        computed_hash = pbkdf2_hmac_sha256(password, salt, iterations)
        
        # Constant-time comparison
        return length(computed_hash) == length(expected_hash) &&
               all(computed_hash .== expected_hash)
    catch e
        @warn "Password verification error" error=e
        return false
    end
end

function pbkdf2_hmac_sha256(password::String, salt::Vector{UInt8}, iterations::Int)
    # Simplified PBKDF2 implementation
    u = SHA.hmac_sha256(Vector{UInt8}(password), salt)
    result = u
    
    for _ in 2:iterations
        u = SHA.hmac_sha256(Vector{UInt8}(password), u)
        result = xor.(result, u)
    end
    
    return result
end

base64encode(data::Vector{UInt8}) = Base64.base64encode(data)
base64decode(str::String) = Base64.base64decode(str)

# ============================================================================
# JWT TOKEN HANDLING
# ============================================================================

"""
    generate_jwt(user_id::UUID, expires_at::DateTime) -> String

Generate JWT token for session.
"""
function generate_jwt(user_id::UUID, expires_at::DateTime)::String
    header = JSON.json(Dict(
        "alg" => "HS256",
        "typ" => "JWT"
    ))
    
    payload = JSON.json(Dict(
        "sub" => string(user_id),
        "exp" => floor(Int, datetime2unix(expires_at)),
        "iat" => floor(Int, datetime2unix(now())),
        "jti" => string(uuid4())
    ))
    
    header_b64 = base64encode(Vector{UInt8}(header))
    payload_b64 = base64encode(Vector{UInt8}(payload))
    
    signature_input = "$header_b64.$payload_b64"
    signature = SHA.hmac_sha256(Vector{UInt8}(JWT_SECRET), Vector{UInt8}(signature_input))
    signature_b64 = base64encode(signature)
    
    "$signature_input.$signature_b64"
end

"""
    validate_jwt(token::String) -> Union{UUID,Nothing}

Validate JWT and return user_id if valid.
"""
function validate_jwt(token::String)::Union{UUID,Nothing}
    try
        parts = split(token, '.')
        length(parts) == 3 || return nothing
        
        # Verify signature
        signature_input = "$(parts[1]).$(parts[2])"
        expected_sig = SHA.hmac_sha256(Vector{UInt8}(JWT_SECRET), Vector{UInt8}(signature_input))
        expected_sig_b64 = base64encode(expected_sig)
        
        parts[3] == expected_sig_b64 || return nothing
        
        # Decode payload
        payload_json = String(base64decode(parts[2]))
        payload = JSON.parse(payload_json)
        
        # Check expiration
        exp = payload["exp"]
        now_unix = floor(Int, datetime2unix(now()))
        exp > now_unix || return nothing
        
        return UUID(payload["sub"])
    catch e
        @warn "JWT validation error" error=e
        return nothing
    end
end

# ============================================================================
# USER MANAGEMENT
# ============================================================================

"""
    register_user!(auth_db::AuthDatabase, username::String, email::String, 
                   password::String; trust_level::Symbol=:standard) -> AuthResult

Register new user account.
"""
function register_user!(auth_db::AuthDatabase, username::String, email::String,
                        password::String; trust_level::Symbol=:standard)::AuthResult
    try
        # Validate inputs
        length(password) >= 8 || return AuthResult(false, nothing, nothing, "Password must be at least 8 characters")
        occursin(r"^[^\s@]+@[^\s@]+\.[^\s@]+$", email) || return AuthResult(false, nothing, nothing, "Invalid email format")
        
        user_id = uuid4()
        hashed_pw = hash_password(password)
        now_time = now()
        
        # Insert user
        SQLite.execute(auth_db.db, """
            INSERT INTO users (id, username, email, hashed_password, trust_level, 
                              created_at, is_active, two_factor_enabled)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """, (string(user_id), username, email, hashed_pw, string(trust_level),
              string(now_time), 1, 0))
        
        # Create default profile
        SQLite.execute(auth_db.db, """
            INSERT INTO user_profiles (user_id, display_name, timezone, locale, metadata)
            VALUES (?, ?, ?, ?, ?)
        """, (string(user_id), username, "UTC", "en_US", "{}"))
        
        # Create default preferences
        default_prefs = JSON.json(Dict(
            "notifications" => Dict("email" => true, "push" => true, "sms" => false),
            "accessibility" => Dict("high_contrast" => false, "large_text" => false),
            "privacy" => Dict("share_usage" => false, "allow_logging" => true),
            "ai_behavior" => Dict("proactive" => true, "voice_response" => true)
        ))
        
        SQLite.execute(auth_db.db, """
            INSERT INTO user_preferences (user_id, notification_settings, 
                accessibility, privacy_settings, ai_behavior)
            VALUES (?, ?, ?, ?, ?)
        """, (string(user_id), 
              JSON.json(Dict("email" => true, "push" => true, "sms" => false)),
              JSON.json(Dict("high_contrast" => false, "large_text" => false)),
              JSON.json(Dict("share_usage" => false, "allow_logging" => true)),
              JSON.json(Dict("proactive" => true, "voice_response" => true))))
        
        # Log registration
        log_audit_event!(auth_db, user_id, "USER_REGISTERED", "New user registration")
        
        user = User(user_id, username, email, hashed_pw, trust_level, now_time, nothing, true, false)
        return AuthResult(true, user, nothing, "Registration successful")
        
    catch e
        if occursin("UNIQUE constraint failed", string(e))
            return AuthResult(false, nothing, nothing, "Username or email already exists")
        end
        @error "Registration error" error=e
        return AuthResult(false, nothing, nothing, "Registration failed: $(e)")
    end
end

"""
    authenticate_user!(auth_db::AuthDatabase, username_or_email::String, 
                       password::String; ip::String="", user_agent::String="") -> AuthResult

Authenticate user and create session.
"""
function authenticate_user!(auth_db::AuthDatabase, username_or_email::String,
                           password::String; ip::String="", user_agent::String="")::AuthResult
    try
        # Find user
        result = SQLite.DBInterface.execute(auth_db.db, """
            SELECT * FROM users 
            WHERE (username = ? OR email = ?) AND is_active = 1
        """, (username_or_email, username_or_email))
        
        row = nothing
        for r in result
            row = r
            break
        end
        
        row === nothing && return AuthResult(false, nothing, nothing, "Invalid credentials")
        
        # Verify password
        verify_password(password, row.hashed_password) || 
            return AuthResult(false, nothing, nothing, "Invalid credentials")
        
        user_id = UUID(row.id)
        
        # Update last login
        now_time = now()
        SQLite.execute(auth_db.db, """
            UPDATE users SET last_login = ? WHERE id = ?
        """, (string(now_time), string(user_id)))
        
        # Create session
        token = create_session!(auth_db, user_id; ip=ip, user_agent=user_agent)
        
        user = User(
            user_id,
            row.username,
            row.email,
            row.hashed_password,
            Symbol(row.trust_level),
            DateTime(row.created_at),
            now_time,
            row.is_active == 1,
            row.two_factor_enabled == 1
        )
        
        log_audit_event!(auth_db, user_id, "USER_LOGIN", "Successful login from $ip")
        
        return AuthResult(true, user, token, "Authentication successful")
        
    catch e
        @error "Authentication error" error=e
        return AuthResult(false, nothing, nothing, "Authentication failed")
    end
end

# ============================================================================
# SESSION MANAGEMENT
# ============================================================================

"""
    create_session!(auth_db::AuthDatabase, user_id::UUID; 
                    ip::String="", user_agent::String="") -> SessionToken

Create new session for user.
"""
function create_session!(auth_db::AuthDatabase, user_id::UUID;
                         ip::String="", user_agent::String="")::SessionToken
    # Check session limit
    result = SQLite.DBInterface.execute(auth_db.db, """
        SELECT COUNT(*) as count FROM sessions 
        WHERE user_id = ? AND is_valid = 1 AND expires_at > ?
    """, (string(user_id), string(now())))
    
    count = 0
    for r in result
        count = r.count
    end
    
    # Revoke oldest if over limit
    if count >= MAX_ACTIVE_SESSIONS
        SQLite.execute(auth_db.db, """
            UPDATE sessions SET is_valid = 0 
            WHERE user_id = ? AND is_valid = 1
            ORDER BY created_at ASC LIMIT 1
        """, (string(user_id),))
    end
    
    # Create new session
    session_id = uuid4()
    now_time = now()
    expires_at = now_time + Hour(SESSION_DURATION_HOURS)
    token = generate_jwt(user_id, expires_at)
    
    SQLite.execute(auth_db.db, """
        INSERT INTO sessions (id, user_id, token, created_at, expires_at, 
                            last_activity, ip_address, user_agent, is_valid)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
    """, (string(session_id), string(user_id), token, string(now_time),
          string(expires_at), string(now_time), ip, user_agent, 1))
    
    SessionToken(token, expires_at, user_id)
end

"""
    validate_session!(auth_db::AuthDatabase, token::String) -> Union{Session,Nothing}

Validate session token and return session info.
"""
function validate_session!(auth_db::AuthDatabase, token::String)::Union{Session,Nothing}
    # Validate JWT first
    user_id = validate_jwt(token)
    user_id === nothing && return nothing
    
    # Check database
    result = SQLite.DBInterface.execute(auth_db.db, """
        SELECT * FROM sessions 
        WHERE token = ? AND is_valid = 1 AND expires_at > ?
    """, (token, string(now())))
    
    row = nothing
    for r in result
        row = r
        break
    end
    
    row === nothing && return nothing
    
    # Update last activity
    now_time = now()
    SQLite.execute(auth_db.db, """
        UPDATE sessions SET last_activity = ? WHERE token = ?
    """, (string(now_time), token))
    
    Session(
        UUID(row.id),
        UUID(row.user_id),
        row.token,
        DateTime(row.created_at),
        DateTime(row.expires_at),
        now_time,
        row.ip_address,
        row.user_agent,
        row.is_valid == 1
    )
end

"""
    revoke_session!(auth_db::AuthDatabase, token::String) -> Bool

Revoke session token.
"""
function revoke_session!(auth_db::AuthDatabase, token::String)::Bool
    try
        SQLite.execute(auth_db.db, """
            UPDATE sessions SET is_valid = 0 WHERE token = ?
        """, (token,))
        
        user_id = validate_jwt(token)
        if user_id !== nothing
            log_audit_event!(auth_db, user_id, "SESSION_REVOKED", "Session manually revoked")
        end
        
        return SQLite.changes(auth_db.db) > 0
    catch e
        @warn "Session revocation error" error=e
        return false
    end
end

"""
    get_active_sessions(auth_db::AuthDatabase, user_id::UUID) -> Vector{Session}

Get all active sessions for user.
"""
function get_active_sessions(auth_db::AuthDatabase, user_id::UUID)::Vector{Session}
    result = SQLite.DBInterface.execute(auth_db.db, """
        SELECT * FROM sessions 
        WHERE user_id = ? AND is_valid = 1 AND expires_at > ?
        ORDER BY last_activity DESC
    """, (string(user_id), string(now())))
    
    sessions = Session[]
    for row in result
        push!(sessions, Session(
            UUID(row.id),
            UUID(row.user_id),
            row.token,
            DateTime(row.created_at),
            DateTime(row.expires_at),
            DateTime(row.last_activity),
            row.ip_address,
            row.user_agent,
            row.is_valid == 1
        ))
    end
    
    sessions
end

# ============================================================================
# PROFILE AND PREFERENCES
# ============================================================================

"""
    get_user_profile(auth_db::AuthDatabase, user_id::UUID) -> Union{UserProfile,Nothing}
"""
function get_user_profile(auth_db::AuthDatabase, user_id::UUID)::Union{UserProfile,Nothing}
    result = SQLite.DBInterface.execute(auth_db.db, """
        SELECT * FROM user_profiles WHERE user_id = ?
    """, (string(user_id),))
    
    for row in result
        return UserProfile(
            UUID(row.user_id),
            row.display_name,
            row.avatar_url === nothing ? nothing : String(row.avatar_url),
            row.timezone,
            row.locale,
            row.bio === nothing ? "" : String(row.bio),
            JSON.parse(row.metadata === nothing ? "{}" : String(row.metadata))
        )
    end
    
    nothing
end

"""
    update_profile!(auth_db::AuthDatabase, user_id::UUID; kwargs...) -> Bool
"""
function update_profile!(auth_db::AuthDatabase, user_id::UUID; kwargs...)::Bool
    try
        allowed_fields = [:display_name, :avatar_url, :timezone, :locale, :bio, :metadata]
        updates = String[]
        values = Any[]
        
        for (key, val) in kwargs
            if key in allowed_fields
                push!(updates, "$(key) = ?")
                if key == :metadata && isa(val, Dict)
                    push!(values, JSON.json(val))
                else
                    push!(values, val)
                end
            end
        end
        
        isempty(updates) && return false
        
        push!(values, string(user_id))
        
        query = "UPDATE user_profiles SET $(join(updates, ", ")) WHERE user_id = ?"
        SQLite.execute(auth_db.db, query, values)
        
        log_audit_event!(auth_db, user_id, "PROFILE_UPDATED", "Profile updated")
        return true
    catch e
        @warn "Profile update error" error=e
        return false
    end
end

"""
    get_preferences(auth_db::AuthDatabase, user_id::UUID) -> Union{UserPreferences,Nothing}
"""
function get_preferences(auth_db::AuthDatabase, user_id::UUID)::Union{UserPreferences,Nothing}
    result = SQLite.DBInterface.execute(auth_db.db, """
        SELECT * FROM user_preferences WHERE user_id = ?
    """, (string(user_id),))
    
    for row in result
        return UserPreferences(
            UUID(row.user_id),
            row.voice_enabled == 1,
            row.voice_speed,
            JSON.parse(row.notification_settings),
            row.theme,
            JSON.parse(row.accessibility),
            JSON.parse(row.privacy_settings),
            JSON.parse(row.ai_behavior)
        )
    end
    
    nothing
end

"""
    update_preferences!(auth_db::AuthDatabase, user_id::UUID; kwargs...) -> Bool
"""
function update_preferences!(auth_db::AuthDatabase, user_id::UUID; kwargs...)::Bool
    try
        allowed = [:voice_enabled, :voice_speed, :notification_settings, 
                   :theme, :accessibility, :privacy_settings, :ai_behavior]
        updates = String[]
        values = Any[]
        
        for (key, val) in kwargs
            if key in allowed
                push!(updates, "$(key) = ?")
                if isa(val, Dict)
                    push!(values, JSON.json(val))
                elseif key == :voice_enabled
                    push!(values, val ? 1 : 0)
                else
                    push!(values, val)
                end
            end
        end
        
        isempty(updates) && return false
        
        push!(values, string(user_id))
        
        query = "UPDATE user_preferences SET $(join(updates, ", ")) WHERE user_id = ?"
        SQLite.execute(auth_db.db, query, values)
        
        log_audit_event!(auth_db, user_id, "PREFERENCES_UPDATED", "Preferences updated")
        return true
    catch e
        @warn "Preferences update error" error=e
        return false
    end
end

# ============================================================================
# AUDIT LOGGING
# ============================================================================

"""
    log_audit_event!(auth_db::AuthDatabase, user_id::Union{UUID,Nothing}, 
                     action::String, details::String)
"""
function log_audit_event!(auth_db::AuthDatabase, user_id::Union{UUID,Nothing},
                          action::String, details::String; ip::String="")
    try
        SQLite.execute(auth_db.db, """
            INSERT INTO auth_audit_log (user_id, action, timestamp, ip_address, details)
            VALUES (?, ?, ?, ?, ?)
        """, (user_id === nothing ? nothing : string(user_id), action, 
              string(now()), ip, details))
    catch e
        @warn "Audit logging error" error=e
    end
end

"""
    get_audit_log(auth_db::AuthDatabase, user_id::UUID; limit::Int=100) -> Vector{Dict}
"""
function get_audit_log(auth_db::AuthDatabase, user_id::UUID; limit::Int=100)::Vector{Dict}
    result = SQLite.DBInterface.execute(auth_db.db, """
        SELECT * FROM auth_audit_log 
        WHERE user_id = ? 
        ORDER BY timestamp DESC 
        LIMIT ?
    """, (string(user_id), limit))
    
    events = Dict[]
    for row in result
        push!(events, Dict(
            "id" => row.id,
            "action" => row.action,
            "timestamp" => row.timestamp,
            "details" => row.details
        ))
    end
    
    events
end

end # module SessionManager
