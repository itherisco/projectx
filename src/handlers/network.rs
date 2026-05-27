use reqwest;
use serde_json::Value;

/// Validates that URL is localhost only (security: prevents external network calls)
fn is_localhost_url(url: &str) -> bool {
    url.starts_with("http://127.0.0.1:") ||
    url.starts_with("http://localhost:") ||
    url.starts_with("http://[::1]:") ||
    url.starts_with("http://[::ffff:127.0.0.1]:")
}

/// Enforces local-only network policy - blocks all non-localhost network access
pub fn enforce_local_only_policy() -> bool {
    // Check if the system is configured for local-only mode
    std::env::var("ITHERIS_LOCAL_ONLY").unwrap_or_else(|_| "true".to_string()) == "true"
}

/// Validates network target is localhost only
pub fn validate_localhost_target(hostname: &str) -> Result<(), String> {
    if !hostname.eq_ignore_ascii_case("localhost") && 
       !hostname.eq_ignore_ascii_case("127.0.0.1") &&
       !hostname.eq_ignore_ascii_case("::1") &&
       !hostname.starts_with("127.0.0.") {
        return Err(format!("External network target blocked by local-only policy: {}", hostname));
    }
    Ok(())
}

pub async fn handle_webhook(data: &str) -> Result<String, String> {
    let client = reqwest::Client::new();
    let payload: Value = serde_json::from_str(data).map_err(|e| e.to_string())?;
    let url = payload["url"].as_str().ok_or("Missing URL".to_string())?;

    // SECURITY: Only allow localhost URLs to prevent external network calls
    if !is_localhost_url(url) {
        return Err(format!("External webhook URLs blocked by security policy: {}", url));
    }

    let response = client.post(url)
        .json(&payload["data"])
        .send()
        .await
        .map_err(|e| e.to_string())?;

    response.text().await.map_err(|e| e.to_string())
}
