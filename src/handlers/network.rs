use reqwest;
use serde_json::Value;

pub async fn handle_webhook(data: &str) -> Result<String, String> {
    let client = reqwest::Client::new();
    let payload: Value = serde_json::from_str(data).map_err(|e| e.to_string())?;
    let url = payload["url"].as_str().ok_or("Missing URL".to_string())?;

    let response = client.post(url)
        .json(&payload["data"])
        .send()
        .await
        .map_err(|e| e.to_string())?;

    response.text().await.map_err(|e| e.to_string())
}
