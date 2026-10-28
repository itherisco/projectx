//! # Sensor Ingestion Socket (Gap C2)
//!
//! This module implements the sensor ingestion Unix socket for receiving
//! sensor data from external sources. Socket path is derived from ITHERIS_SOCKET_PATH.
//!
//! ## Protocol
//!
//! The sensor data protocol is JSON-based with the following structure:
//!
//! ```json
//! {
//!   "sensor_id": "string",
//!   "sensor_type": "temperature|humidity|pressure|motion|light|gpio|custom",
//!   "value": "numeric or string",
//!   "unit": "string",
//!   "timestamp": "ISO8601",
//!   "metadata": {}
//! }
//! ```
//!
//! ## Security
//!
//! - Input validation on all incoming sensor data
//! - Rate limiting to prevent DoS
//! - Type validation for sensor values

use std::collections::HashMap;
use std::io::{Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use chrono::{self, DateTime, Utc};
use log;
use serde::{Deserialize, Serialize};
use tokio::sync::mpsc;

/// Get sensor socket path from environment or derive from ITHERIS_SOCKET_PATH
pub fn sensor_socket_path() -> String {
    std::env::var("ITHERIS_SENSOR_SOCKET_PATH")
        .unwrap_or_else(|_| crate::ipc_server::socket_path_sensor())
}

/// Maximum buffer size for incoming sensor data
const MAX_BUFFER_SIZE: usize = 8192;

/// Rate limit: max messages per second
const RATE_LIMIT_PER_SECOND: u32 = 100;

/// Sensor data types
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum SensorType {
    Temperature,
    Humidity,
    Pressure,
    Motion,
    Light,
    Gpio,
    Custom,
}

impl Default for SensorType {
    fn default() -> Self {
        SensorType::Custom
    }
}

impl std::fmt::Display for SensorType {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SensorType::Temperature => write!(f, "temperature"),
            SensorType::Humidity => write!(f, "humidity"),
            SensorType::Pressure => write!(f, "pressure"),
            SensorType::Motion => write!(f, "motion"),
            SensorType::Light => write!(f, "light"),
            SensorType::Gpio => write!(f, "gpio"),
            SensorType::Custom => write!(f, "custom"),
        }
    }
}

/// Incoming sensor data from the Unix socket
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SensorData {
    /// Unique sensor identifier
    pub sensor_id: String,
    /// Type of sensor
    #[serde(rename = "sensor_type")]
    pub sensor_type: SensorType,
    /// Sensor value (numeric or string)
    pub value: serde_json::Value,
    /// Unit of measurement
    pub unit: Option<String>,
    /// ISO8601 timestamp
    pub timestamp: Option<String>,
    /// Additional metadata
    pub metadata: Option<HashMap<String, serde_json::Value>>,
    /// Brick ID - identifies the physical Lego device this sensor belongs to (Phase 3C - Gap B5, C3)
    #[serde(default)]
    pub brick_id: Option<String>,
}

impl SensorData {
    /// Validate sensor data
    pub fn validate(&self) -> Result<(), SensorValidationError> {
        // Validate sensor_id
        if self.sensor_id.is_empty() {
            return Err(SensorValidationError::InvalidSensorId(
                "sensor_id cannot be empty".to_string(),
            ));
        }

        if self.sensor_id.len() > 256 {
            return Err(SensorValidationError::InvalidSensorId(
                "sensor_id too long (max 256 chars)".to_string(),
            ));
        }

        // Validate sensor_type
        if self.sensor_type == SensorType::Custom
            && self
                .sensor_id
                .chars()
                .any(|c| !c.is_alphanumeric() && c != '_')
        {
            return Err(SensorValidationError::InvalidSensorType(
                "sensor_id contains invalid characters".to_string(),
            ));
        }

        // Validate value based on type
        match self.sensor_type {
            SensorType::Temperature | SensorType::Humidity | SensorType::Pressure => {
                if !self.value.is_number() {
                    return Err(SensorValidationError::InvalidValue(
                        "Temperature/humidity/pressure must be numeric".to_string(),
                    ));
                }
            }
            SensorType::Light | SensorType::Motion => {
                // Can be numeric or boolean
                if !self.value.is_number() && !self.value.is_boolean() {
                    return Err(SensorValidationError::InvalidValue(
                        "Light/motion must be numeric or boolean".to_string(),
                    ));
                }
            }
            _ => {}
        }

        Ok(())
    }

    /// Get numeric value if applicable
    pub fn numeric_value(&self) -> Option<f64> {
        self.value.as_f64()
    }

    /// Get boolean value if applicable
    pub fn bool_value(&self) -> Option<bool> {
        self.value.as_bool()
    }

    /// Get timestamp as epoch milliseconds
    pub fn timestamp_ms(&self) -> Option<i64> {
        self.timestamp.as_ref().and_then(|ts| {
            // Try parsing as ISO8601
            DateTime::parse_from_rfc3339(ts)
                .ok()
                .map(|dt| dt.timestamp_millis())
        })
    }
}

/// Sensor validation errors
#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum SensorValidationError {
    InvalidSensorId(String),
    InvalidSensorType(String),
    InvalidValue(String),
    RateLimited,
    ParseError(String),
}

impl std::fmt::Display for SensorValidationError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SensorValidationError::InvalidSensorId(msg) => {
                write!(f, "Invalid sensor ID: {}", msg)
            }
            SensorValidationError::InvalidSensorType(msg) => {
                write!(f, "Invalid sensor type: {}", msg)
            }
            SensorValidationError::InvalidValue(msg) => {
                write!(f, "Invalid value: {}", msg)
            }
            SensorValidationError::RateLimited => {
                write!(f, "Rate limit exceeded")
            }
            SensorValidationError::ParseError(msg) => {
                write!(f, "Parse error: {}", msg)
            }
        }
    }
}

impl std::error::Error for SensorValidationError {}

/// Validated sensor data ready for routing
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ValidatedSensorData {
    /// Original sensor data
    pub data: SensorData,
    /// Reception timestamp (epoch ms)
    pub received_at: i64,
    /// Validation status
    pub is_valid: bool,
    /// Validation error if any
    pub error: Option<String>,
    /// Brick ID from sensor data (for reference after validation)
    pub brick_id: Option<String>,
}

/// Sensor event for routing to Julia brain
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SensorEvent {
    /// Unique event ID
    pub event_id: String,
    /// Sensor ID
    pub sensor_id: String,
    /// Sensor type
    pub sensor_type: SensorType,
    /// Value as string
    pub value: String,
    /// Unit
    pub unit: Option<String>,
    /// Timestamp
    pub timestamp: i64,
    /// Reception time
    pub received_at: i64,
    /// Brick ID - identifies the physical Lego device (Phase 3C - Gap B5, C3)
    pub brick_id: Option<String>,
}

impl From<&ValidatedSensorData> for SensorEvent {
    fn from(validated: &ValidatedSensorData) -> Self {
        SensorEvent {
            event_id: uuid::Uuid::new_v4().to_string(),
            sensor_id: validated.data.sensor_id.clone(),
            sensor_type: validated.data.sensor_type.clone(),
            value: validated.data.value.to_string(),
            unit: validated.data.unit.clone(),
            timestamp: validated.data.timestamp_ms().unwrap_or_else(|| {
                SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .unwrap()
                    .as_millis() as i64
            }),
            received_at: validated.received_at,
            brick_id: validated.data.brick_id.clone(),
        }
    }
}

/// Rate limiter for sensor ingestion using token bucket algorithm
#[derive(Debug)]
struct RateLimiter {
    capacity: u32,
    tokens: u32,
    last_refilled: Instant,
    refill_rate: u32, // tokens per second
}

impl RateLimiter {
    fn new(max_per_second: u32) -> Self {
        RateLimiter {
            capacity: max_per_second * 2, // Allow bursts up to 2x the rate
            tokens: max_per_second,       // Start at stated rate limit
            last_refilled: Instant::now(),
            refill_rate: max_per_second,
        }
    }

    #[allow(dead_code)]
    /// Create with custom burst capacity
    fn with_burst_capacity(max_per_second: u32, burst_capacity: u32) -> Self {
        RateLimiter {
            capacity: burst_capacity,
            tokens: burst_capacity,
            last_refilled: Instant::now(),
            refill_rate: max_per_second,
        }
    }

    fn check(&mut self) -> bool {
        let now = Instant::now();
        let elapsed = now.duration_since(self.last_refilled);

        // Refill tokens based on elapsed time
        let tokens_to_add = (elapsed.as_secs_f32() * self.refill_rate as f32) as u32;
        if tokens_to_add > 0 {
            self.tokens = (self.tokens + tokens_to_add).min(self.capacity);
            self.last_refilled = now;
        }

        if self.tokens == 0 {
            return false;
        }

        self.tokens -= 1;
        true
    }
}

/// Sensor ingestion error
#[derive(Debug)]
pub enum SensorIngestionError {
    SocketCreationFailed(String),
    SocketBindFailed(String),
    ConnectionError(String),
    ReadError(String),
    WriteError(String),
    ValidationFailed(SensorValidationError),
}

impl std::fmt::Display for SensorIngestionError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SensorIngestionError::SocketCreationFailed(msg) => {
                write!(f, "Socket creation failed: {}", msg)
            }
            SensorIngestionError::SocketBindFailed(msg) => {
                write!(f, "Socket bind failed: {}", msg)
            }
            SensorIngestionError::ConnectionError(msg) => {
                write!(f, "Connection error: {}", msg)
            }
            SensorIngestionError::ReadError(msg) => {
                write!(f, "Read error: {}", msg)
            }
            SensorIngestionError::WriteError(msg) => {
                write!(f, "Write error: {}", msg)
            }
            SensorIngestionError::ValidationFailed(err) => {
                write!(f, "Validation failed: {}", err)
            }
        }
    }
}

impl std::error::Error for SensorIngestionError {}

impl From<SensorValidationError> for SensorIngestionError {
    fn from(err: SensorValidationError) -> Self {
        SensorIngestionError::ValidationFailed(err)
    }
}

/// Sensor ingestion handler
pub struct SensorIngestion {
    socket_path: String,
    running: Arc<Mutex<bool>>,
    validated_tx: Option<mpsc::Sender<SensorEvent>>,
    rate_limiter: Arc<Mutex<RateLimiter>>,
}

impl SensorIngestion {
    /// Create a new sensor ingestion handler
    pub fn new() -> Self {
        SensorIngestion {
            socket_path: sensor_socket_path(),
            running: Arc::new(Mutex::new(false)),
            validated_tx: None,
            rate_limiter: Arc::new(Mutex::new(RateLimiter::new(RATE_LIMIT_PER_SECOND))),
        }
    }

    /// Create with custom socket path
    pub fn with_socket_path(path: &str) -> Self {
        SensorIngestion {
            socket_path: path.to_string(),
            running: Arc::new(Mutex::new(false)),
            validated_tx: None,
            rate_limiter: Arc::new(Mutex::new(RateLimiter::new(RATE_LIMIT_PER_SECOND))),
        }
    }

    /// Set the channel for validated sensor events
    pub fn set_event_channel(&mut self, tx: mpsc::Sender<SensorEvent>) {
        self.validated_tx = Some(tx);
    }

    /// Create the Unix socket listener
    pub fn create_socket(&self) -> Result<UnixListener, SensorIngestionError> {
        let socket_path = &self.socket_path;

        // Remove existing socket file
        if Path::new(socket_path).exists() {
            std::fs::remove_file(socket_path).map_err(|e| {
                SensorIngestionError::SocketCreationFailed(format!(
                    "Failed to remove existing socket: {}",
                    e
                ))
            })?;
        }

        // Create Unix socket
        let listener = UnixListener::bind(socket_path).map_err(|e| {
            SensorIngestionError::SocketBindFailed(format!("Failed to bind socket: {}", e))
        })?;

        // Set non-blocking mode
        listener.set_nonblocking(true).map_err(|e| {
            SensorIngestionError::SocketCreationFailed(format!("Failed to set non-blocking: {}", e))
        })?;

        // Set socket permissions (owner read/write only for security)
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let metadata = std::fs::metadata(socket_path).ok();
            if let Some(meta) = metadata {
                let mut perms = meta.permissions();
                perms.set_mode(0o660);
                let _ = std::fs::set_permissions(socket_path, perms);
            }
        }

        Ok(listener)
    }

    /// Process incoming sensor data
    fn process_data(&self, raw_data: &[u8]) -> ValidatedSensorData {
        let received_at = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_millis() as i64;

        // Parse JSON
        let parsed: Result<SensorData, _> = serde_json::from_slice(raw_data);

        match parsed {
            Ok(mut data) => {
                // Add timestamp if not provided
                if data.timestamp.is_none() {
                    data.timestamp = Some(Utc::now().to_rfc3339());
                }

                // Validate
                let validation_result = data.validate();
                match validation_result {
                    Ok(()) => ValidatedSensorData {
                        data: data.clone(),
                        received_at,
                        is_valid: true,
                        error: None,
                        brick_id: data.brick_id.clone(),
                    },
                    Err(e) => ValidatedSensorData {
                        data: data.clone(),
                        received_at,
                        is_valid: false,
                        error: Some(e.to_string()),
                        brick_id: data.brick_id.clone(),
                    },
                }
            }
            Err(e) => ValidatedSensorData {
                data: SensorData {
                    sensor_id: "parse_error".to_string(),
                    sensor_type: SensorType::Custom,
                    value: serde_json::Value::Null,
                    unit: None,
                    timestamp: None,
                    metadata: None,
                    brick_id: None,
                },
                received_at,
                is_valid: false,
                error: Some(format!("JSON parse error: {}", e)),
                brick_id: None,
            },
        }
    }

    /// Handle a client connection
    fn handle_connection(&self, mut stream: UnixStream) -> Option<SensorEvent> {
        // Rate limiting
        {
            let mut limiter = self.rate_limiter.lock().unwrap();
            if !limiter.check() {
                // Rate limited - try to send error response
                let _ = stream.write_all(b"{\"error\":\"rate_limited\"}");
                return None;
            }
        }

        // Read data
        let mut buffer = [0u8; MAX_BUFFER_SIZE];
        let bytes_read = stream.read(&mut buffer).ok()?;

        if bytes_read == 0 {
            return None;
        }

        let raw_data = &buffer[..bytes_read];

        // Process and validate
        let validated = self.process_data(raw_data);

        // Log validation result
        if !validated.is_valid {
            log::warn!("Invalid sensor data: {:?}", validated.error);
            // Still respond with error
            #[derive(Serialize)]
            struct SensorErrorResponse<'a> {
                status: &'static str,
                error: Option<&'a str>,
            }
            let error_msg = SensorErrorResponse {
                status: "error",
                error: validated.error.as_deref(),
            };
            let _ = serde_json::to_writer(&mut stream, &error_msg);
            return None;
        }

        // Create sensor event
        let event = SensorEvent::from(&validated);

        // Send success response
        #[derive(Serialize)]
        struct SensorOkResponse<'a> {
            status: &'static str,
            event_id: &'a str,
            sensor_id: &'a str,
            timestamp: i64,
        }
        let response = SensorOkResponse {
            status: "ok",
            event_id: &event.event_id,
            sensor_id: &event.sensor_id,
            timestamp: event.timestamp,
        };
        let _ = serde_json::to_writer(&mut stream, &response);

        Some(event)
    }

    /// Run the socket server (blocking)
    pub fn run(&self) -> Result<(), SensorIngestionError> {
        let listener = self.create_socket()?;

        // Mark as running
        {
            let mut running = self.running.lock().unwrap();
            *running = true;
        }

        log::info!("Sensor ingestion socket listening at {}", self.socket_path);

        // Set up SIGINT handler for graceful shutdown
        let running = self.running.clone();

        // Accept connections in a loop
        loop {
            // Check if we should stop
            {
                let r = running.lock().unwrap();
                if !*r {
                    break;
                }
            }

            // Accept with non-blocking approach
            listener.set_nonblocking(true).ok();
            match listener.accept() {
                Ok((stream, _addr)) => {
                    if let Some(event) = self.handle_connection(stream) {
                        // Send to channel if available
                        if let Some(ref tx) = self.validated_tx {
                            let _ = tx.blocking_send(event);
                        }
                    }
                }
                Err(ref e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                    // Timeout, continue
                }
                Err(e) => {
                    log::error!("Accept error: {}", e);
                }
            }
        }

        // Clean up socket file
        let _ = std::fs::remove_file(&self.socket_path);

        Ok(())
    }

    /// Stop the server
    pub fn stop(&self) {
        let mut running = self.running.lock().unwrap();
        *running = false;
    }

    /// Check if running
    pub fn is_running(&self) -> bool {
        *self.running.lock().unwrap()
    }
}

impl Default for SensorIngestion {
    fn default() -> Self {
        Self::new()
    }
}

/// Create the sensor socket (blocking function as per implementation requirements)
pub fn create_sensor_socket() -> Result<UnixListener, SensorIngestionError> {
    let socket_path = sensor_socket_path();

    // Remove existing socket
    if Path::new(&socket_path).exists() {
        std::fs::remove_file(&socket_path).map_err(|e| {
            SensorIngestionError::SocketCreationFailed(format!(
                "Failed to remove existing socket: {}",
                e
            ))
        })?;
    }

    let listener = UnixListener::bind(&socket_path).map_err(|e| {
        SensorIngestionError::SocketBindFailed(format!("Failed to bind socket: {}", e))
    })?;

    listener.set_nonblocking(true).map_err(|e| {
        SensorIngestionError::SocketCreationFailed(format!("Failed to set non-blocking: {}", e))
    })?;

    // Set socket permissions
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if let Ok(metadata) = std::fs::metadata(&socket_path) {
            let mut perms = metadata.permissions();
            perms.set_mode(0o660);
            let _ = std::fs::set_permissions(&socket_path, perms);
        }
    }

    log::info!("Sensor socket created at {}", socket_path);

    Ok(listener)
}

/// Parse and validate incoming sensor data
pub fn parse_sensor_data(raw: &[u8]) -> Result<ValidatedSensorData, SensorValidationError> {
    let parsed: SensorData = serde_json::from_slice(raw)
        .map_err(|e| SensorValidationError::ParseError(e.to_string()))?;

    parsed.validate()?;

    let received_at = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64;

    Ok(ValidatedSensorData {
        data: parsed.clone(),
        received_at,
        is_valid: true,
        error: None,
        brick_id: parsed.brick_id.clone(),
    })
}

/// Convert validated sensor data to sensor event for Julia brain
pub fn to_sensor_event(validated: &ValidatedSensorData) -> SensorEvent {
    SensorEvent::from(validated)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_sensor_data_validation() {
        // Valid sensor data
        let data = SensorData {
            sensor_id: "temp_sensor_1".to_string(),
            sensor_type: SensorType::Temperature,
            value: serde_json::json!(25.5),
            unit: Some("celsius".to_string()),
            timestamp: Some("2024-01-01T00:00:00Z".to_string()),
            metadata: None,
            brick_id: Some("brick_001".to_string()),
        };
        assert!(data.validate().is_ok());

        // Invalid: empty sensor_id
        let mut invalid_data = data.clone();
        invalid_data.sensor_id = "".to_string();
        assert!(invalid_data.validate().is_err());

        // Invalid: wrong type for temperature
        let mut invalid_type = data.clone();
        invalid_type.value = serde_json::json!("hot");
        assert!(invalid_type.validate().is_err());
    }

    #[test]
    fn test_rate_limiter() {
        let mut limiter = RateLimiter::new(3);

        // Should allow 3 requests (initial capacity)
        assert!(limiter.check());
        assert!(limiter.check());
        assert!(limiter.check());

        // Should block 4th (bucket empty)
        assert!(!limiter.check());

        // Wait for refill and allow another request
        std::thread::sleep(std::time::Duration::from_millis(400));
        assert!(limiter.check());
    }

    #[test]
    fn test_parse_sensor_data() {
        let json = r#"{
            "sensor_id": "test_sensor",
            "sensor_type": "temperature",
            "value": 22.5,
            "unit": "celsius",
            "brick_id": "brick_001"
        }"#;

        let result = parse_sensor_data(json.as_bytes());
        assert!(result.is_ok());
        assert_eq!(result.unwrap().data.sensor_id, "test_sensor");
    }
}
