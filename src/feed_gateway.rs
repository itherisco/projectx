//! Sovereign Gateway - File-based IPC for external feed ingestion
//!
//! This module safely fetches external data (RSS/JSON feeds) and drops sanitized
//! payloads into the incoming directory for Julia Cortex to consume.

use std::fs::File;
use std::io::Write;
use std::path::PathBuf;
use serde::{Deserialize, Serialize};
use chrono::Utc;
use regex::Regex;

/// Configuration for the feed gateway
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FeedConfig {
    /// Directory for incoming feed payloads
    pub incoming_dir: PathBuf,
    /// Directory for archived/processed payloads
    pub archive_dir: PathBuf,
    /// Maximum payload size in bytes (default: 1MB)
    pub max_payload_bytes: usize,
    /// Feed refresh interval in seconds
    pub refresh_interval_secs: u64,
    /// List of allowed feed URLs (enforced for security)
    pub allowed_feeds: Vec<String>,
    /// Feed type for categorization (cve, financial, news)
    pub feed_type: String,
}

impl Default for FeedConfig {
    fn default() -> Self {
        Self {
            incoming_dir: PathBuf::from("/tmp/itheris_gateway/incoming"),
            archive_dir: PathBuf::from("/tmp/itheris_gateway/archive"),
            max_payload_bytes: 1024 * 1024, // 1MB
            refresh_interval_secs: 30,
            allowed_feeds: vec![
                "https://nvd.nist.gov/feeds/xml/cve/misc/nvd-rss.xml".to_string(),
                "https://www.cisa.gov/news-events/cybersecurity-advisories/rss".to_string(),
                "https://feeds.bloomberg.com/markets/rss.xml".to_string(),
                "https://www.reuters.com/tools/rss_xml".to_string(),
            ],
            feed_type: "cve".to_string(),
        }
    }
}

/// Sanitized feed payload structure
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FeedPayload {
    pub feed_url: String,
    pub fetched_at: String,
    pub sanitized_content: String,
    pub content_type: String,
    pub entry_count: usize,
    pub feed_type: String,
}

/// Sanitize HTML/XML content - removes scripts, styles, and excessive markup
fn sanitize_content(content: &str) -> String {
    let mut sanitized = content.to_string();
    
    // Remove script tags and content (non-greedy)
    if let Ok(re_script) = Regex::new(r"(?s)<script[^>]*>.*?</script>") {
        sanitized = re_script.replace_all(&sanitized, "").to_string();
    }
    
    // Remove style tags and content (non-greedy)
    if let Ok(re_style) = Regex::new(r"(?s)<style[^>]*>.*?</style>") {
        sanitized = re_style.replace_all(&sanitized, "").to_string();
    }
    
    // Remove HTML comments
    if let Ok(re_comments) = Regex::new(r"<!--.*?-->") {
        sanitized = re_comments.replace_all(&sanitized, "").to_string();
    }
    
    // Remove excessive whitespace
    if let Ok(re_whitespace) = Regex::new(r"\s+") {
        sanitized = re_whitespace.replace_all(&sanitized, " ").to_string();
    }
    
    sanitized
}

/// Fetch and sanitize a feed, returning a FeedPayload
pub async fn fetch_and_sanitize_feed(url: &str, config: &FeedConfig) -> Result<FeedPayload, String> {
    // Verify URL is in allowed list
    if !config.allowed_feeds.iter().any(|f| url.starts_with(f)) && !url.starts_with("file://") {
        return Err(format!("Feed URL not in allowlist: {}", url));
    }
    
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(30))
        .build()
        .map_err(|e| e.to_string())?;
    
    let response = client.get(url)
        .send()
        .await
        .map_err(|e| e.to_string())?;
    
    let content = response.text()
        .await
        .map_err(|e| e.to_string())?;
    
    // Truncate if too large
    let sanitized = if content.len() > config.max_payload_bytes {
        sanitize_content(&content[..config.max_payload_bytes])
    } else {
        sanitize_content(&content)
    };
    
    // Determine content type
    let content_type = if url.ends_with(".xml") || url.ends_with("/rss") {
        "xml"
    } else if url.ends_with(".json") {
        "json"
    } else {
        "html"
    };
    
    // Count entries (rough estimate)
    let entry_count = sanitized.matches("<item>").count()
        .max(sanitized.matches("<entry>").count());
    
    Ok(FeedPayload {
        feed_url: url.to_string(),
        fetched_at: Utc::now().to_rfc3339(),
        sanitized_content: sanitized,
        content_type: content_type.to_string(),
        entry_count,
        feed_type: config.feed_type.clone(),
    })
}

/// Write feed payload to incoming directory
pub fn write_payload(payload: &FeedPayload, incoming_dir: &PathBuf) -> Result<PathBuf, String> {
    std::fs::create_dir_all(incoming_dir)
        .map_err(|e| format!("Failed to create incoming dir: {}", e))?;
    
    // Use feed_type in filename for categorization
    let filename = format!(
        "feed_{}_{}.json",
        payload.feed_type,
        Utc::now().timestamp_millis()
    );
    
    let filepath = incoming_dir.join(&filename);
    let json_content = serde_json::to_string_pretty(&payload)
        .map_err(|e| e.to_string())?;
    
    let mut file = File::create(&filepath)
        .map_err(|e| format!("Failed to create file: {}", e))?;
    
    file.write_all(json_content.as_bytes())
        .map_err(|e| format!("Failed to write payload: {}", e))?;
    
    Ok(filepath)
}

/// Archive a processed payload
pub fn archive_payload(filepath: &PathBuf, archive_dir: &PathBuf) -> Result<(), String> {
    std::fs::create_dir_all(archive_dir)
        .map_err(|e| format!("Failed to create archive dir: {}", e))?;
    
    if let Some(filename) = filepath.file_name() {
        let archive_path = archive_dir.join(filename);
        std::fs::rename(filepath, &archive_path)
            .map_err(|e| format!("Failed to archive payload: {}", e))?;
    }
    
    Ok(())
}

/// Initialize gateway directories and return config
pub fn init_gateway() -> FeedConfig {
    let config = FeedConfig::default();
    
    // Expand paths from environment if set
    let mut config = config;
    
    if let Ok(incoming) = std::env::var("ITHERIS_GATEWAY_INCOMING") {
        config.incoming_dir = PathBuf::from(incoming);
    }
    
    if let Ok(archive) = std::env::var("ITHERIS_GATEWAY_ARCHIVE") {
        config.archive_dir = PathBuf::from(archive);
    }
    
    // Ensure directories exist
    std::fs::create_dir_all(&config.incoming_dir).ok();
    std::fs::create_dir_all(&config.archive_dir).ok();
    
    config
}