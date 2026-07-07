//! # Voice Service - STT/TTS Integration
//!
//! Provides voice interaction capabilities:
//! - Speech-to-Text (STT) via Whisper/Groq API
//! - Text-to-Speech (TTS) via OpenAI/Groq API
//! - Wake word detection
//! - Voice session management
//!
//! Architecture:
//! - Runs in dedicated thread for audio I/O
//! - Communicates with ZMQ server for command injection
//! - Supports both cloud APIs and local models

use reqwest;
use serde::{Deserialize, Serialize};
use std::sync::{Arc, Mutex};
use std::time::Duration;

/// Voice service configuration
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct VoiceConfig {
    /// Enable/disable voice
    pub enabled: bool,
    /// STT provider: "openai", "groq", "local"
    pub stt_provider: String,
    /// TTS provider: "openai", "groq", "local"
    pub tts_provider: String,
    /// API key for cloud STT/TTS
    pub api_key: Option<String>,
    /// TTS voice: alloy, echo, fable, onyx, nova, shimmer
    pub tts_voice: String,
    /// TTS model: tts-1, tts-1-hd
    pub tts_model: String,
    /// STT model: whisper-1
    pub stt_model: String,
    /// Wake word to activate voice
    pub wake_word: String,
    /// Audio sample rate
    pub sample_rate: u32,
    /// Silence threshold for voice activity detection
    pub silence_threshold: f32,
    /// Seconds of silence to end utterance
    pub silence_timeout_secs: f32,
    /// Maximum recording duration in seconds
    pub max_record_secs: u32,
}

impl Default for VoiceConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            stt_provider: "groq".to_string(),
            tts_provider: "groq".to_string(),
            api_key: None,
            tts_voice: "nova".to_string(),
            tts_model: "tts-1".to_string(),
            stt_model: "whisper-1".to_string(),
            wake_word: "itheris".to_string(),
            sample_rate: 16000,
            silence_threshold: 0.01,
            silence_timeout_secs: 1.5,
            max_record_secs: 30,
        }
    }
}

impl VoiceConfig {
    /// Load from environment variables
    pub fn from_env() -> Self {
        Self {
            enabled: std::env::var("ITHERIS_VOICE_ENABLED")
                .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
                .unwrap_or(true),
            stt_provider: std::env::var("ITHERIS_STT_PROVIDER")
                .unwrap_or_else(|_| "local".to_string()),
            tts_provider: std::env::var("ITHERIS_TTS_PROVIDER")
                .unwrap_or_else(|_| "groq".to_string()),
            api_key: std::env::var("ITHERIS_GROQ_API_KEY").ok(),
            tts_voice: std::env::var("ITHERIS_TTS_VOICE").unwrap_or_else(|_| "nova".to_string()),
            tts_model: std::env::var("ITHERIS_TTS_MODEL").unwrap_or_else(|_| "tts-1".to_string()),
            stt_model: std::env::var("ITHERIS_STT_MODEL")
                .unwrap_or_else(|_| "whisper-1".to_string()),
            wake_word: std::env::var("ITHERIS_WAKE_WORD").unwrap_or_else(|_| "itheris".to_string()),
            sample_rate: std::env::var("ITHERIS_SAMPLE_RATE")
                .ok()
                .and_then(|v| v.parse().ok())
                .unwrap_or(16000),
            silence_threshold: std::env::var("ITHERIS_SILENCE_THRESHOLD")
                .ok()
                .and_then(|v| v.parse().ok())
                .unwrap_or(0.01),
            silence_timeout_secs: std::env::var("ITHERIS_SILENCE_TIMEOUT")
                .ok()
                .and_then(|v| v.parse().ok())
                .unwrap_or(1.5),
            max_record_secs: std::env::var("ITHERIS_MAX_RECORD_SECS")
                .ok()
                .and_then(|v| v.parse().ok())
                .unwrap_or(30),
        }
    }
}

/// STT response
#[derive(Debug, Deserialize)]
struct STTResponse {
    text: String,
}

/// TTS request
#[derive(Debug, Serialize)]
struct TTSRequest {
    model: String,
    input: String,
    voice: String,
}

/// Voice service state
pub struct VoiceService {
    config: VoiceConfig,
    client: reqwest::Client,
    is_recording: Arc<Mutex<bool>>,
    is_speaking: Arc<Mutex<bool>>,
    last_transcript: Arc<Mutex<String>>,
}

impl VoiceService {
    /// Create new voice service
    pub fn new(config: VoiceConfig) -> Option<Self> {
        if !config.enabled {
            log::info!("Voice service disabled");
            return None;
        }

        if config.api_key.is_none() {
            log::info!("Voice service operating in local-only mode - no external API configured");
            // Still create service, but external features will be disabled
        }

        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(60))
            .build()
            .ok()?;

        Some(Self {
            config,
            client,
            is_recording: Arc::new(Mutex::new(false)),
            is_speaking: Arc::new(Mutex::new(false)),
            last_transcript: Arc::new(Mutex::new(String::new())),
        })
    }

    /// Check if voice is available
    pub fn is_available(&self) -> bool {
        self.config.enabled && self.config.api_key.is_some()
    }

    /// Get configuration
    pub fn config(&self) -> &VoiceConfig {
        &self.config
    }

    /// Transcribe audio using STT API
    pub async fn transcribe(&self, audio_data: &[u8]) -> Result<String, String> {
        if audio_data.is_empty() {
            return Ok(String::new());
        }

        let api_key = self
            .config
            .api_key
            .as_ref()
            .ok_or("API key not configured")?;

        // Use Groq API for STT (faster, cheaper)
        let url = if self.config.stt_provider == "openai" {
            "https://api.openai.com/v1/audio/transcriptions"
        } else {
            "https://api.groq.com/openai/v1/audio/transcriptions"
        };

        // Create multipart form
        let form = reqwest::multipart::Form::new()
            .text("model", self.config.stt_model.clone())
            .part(
                "file",
                reqwest::multipart::Part::bytes(audio_data.to_vec())
                    .file_name("audio.wav")
                    .mime_str("audio/wav")
                    .map_err(|e| e.to_string())?,
            );

        let response = self
            .client
            .post(url)
            .header("Authorization", format!("Bearer {}", api_key))
            .multipart(form)
            .send()
            .await
            .map_err(|e| format!("STT request failed: {}", e))?;

        if !response.status().is_success() {
            let error_text = response
                .text()
                .await
                .unwrap_or_else(|_| "Unknown error".to_string());
            return Err(format!("STT API error: {}", error_text));
        }

        let result: STTResponse = response
            .json()
            .await
            .map_err(|e| format!("Failed to parse STT response: {}", e))?;

        Ok(result.text)
    }

    /// Synthesize speech using TTS API
    pub async fn speak(&self, text: &str) -> Result<Vec<u8>, String> {
        if text.is_empty() {
            return Ok(Vec::new());
        }

        let api_key = self
            .config
            .api_key
            .as_ref()
            .ok_or("API key not configured")?;

        // Use Groq/OpenAI TTS
        let url = if self.config.tts_provider == "openai" {
            "https://api.openai.com/v1/audio/speech"
        } else {
            "https://api.groq.com/openai/v1/audio/speech"
        };

        let request = TTSRequest {
            model: self.config.tts_model.clone(),
            input: text.to_string(),
            voice: self.config.tts_voice.clone(),
        };

        *self.is_speaking.lock().unwrap() = true;

        let response = self
            .client
            .post(url)
            .header("Authorization", format!("Bearer {}", api_key))
            .header("Content-Type", "application/json")
            .json(&request)
            .send()
            .await
            .map_err(|e| format!("TTS request failed: {}", e))?;

        *self.is_speaking.lock().unwrap() = false;

        if !response.status().is_success() {
            let error_text = response
                .text()
                .await
                .unwrap_or_else(|_| "Unknown error".to_string());
            return Err(format!("TTS API error: {}", error_text));
        }

        let audio_data = response
            .bytes()
            .await
            .map_err(|e| format!("Failed to read TTS audio: {}", e))?;

        Ok(audio_data.to_vec())
    }

    /// Check for wake word in transcript
    pub fn check_wake_word(&self, transcript: &str) -> bool {
        let transcript_lower = transcript.to_lowercase();
        let wake_word_lower = self.config.wake_word.to_lowercase();

        transcript_lower.contains(&wake_word_lower)
            || transcript_lower.contains("hey itheris")
            || transcript_lower.contains("ok itheris")
            || transcript_lower.contains("hello itheris")
    }

    /// Strip wake word from transcript
    pub fn strip_wake_word(&self, transcript: &str) -> String {
        let wake_words = [
            &format!("{} ", self.config.wake_word.to_lowercase()),
            &format!("{}, ", self.config.wake_word.to_lowercase()),
            "hey itheris ",
            "hey itheris, ",
            "ok itheris ",
            "ok itheris, ",
            "hello itheris ",
            "hello itheris, ",
        ];

        let mut result = transcript.to_string();
        let lower = transcript.to_lowercase();

        for ww in &wake_words {
            if lower.starts_with(ww) {
                result = transcript[ww.len()..].to_string();
                break;
            }
        }

        result.trim().to_string()
    }

    /// Get last transcript
    pub fn last_transcript(&self) -> String {
        self.last_transcript.lock().unwrap().clone()
    }

    /// Check if currently recording
    pub fn is_recording(&self) -> bool {
        *self.is_recording.lock().unwrap()
    }

    /// Check if currently speaking
    pub fn is_speaking(&self) -> bool {
        *self.is_speaking.lock().unwrap()
    }
}

impl Clone for VoiceService {
    fn clone(&self) -> Self {
        Self {
            config: self.config.clone(),
            client: self.client.clone(),
            is_recording: Arc::new(Mutex::new(false)),
            is_speaking: Arc::new(Mutex::new(false)),
            last_transcript: Arc::new(Mutex::new(String::new())),
        }
    }
}

/// Start voice service in background thread
/// Note: Actual audio I/O would be handled by the GUI/client
/// This service provides the API integration
pub fn start_voice_service() -> Option<VoiceService> {
    let config = VoiceConfig::from_env();

    if !config.enabled {
        log::info!("Voice service disabled via configuration");
        return None;
    }

    let service = VoiceService::new(config)?;

    if service.is_available() {
        log::info!(
            "🎤 Voice service initialized (STT: {}, TTS: {})",
            service.config().stt_provider,
            service.config().tts_provider
        );
        log::info!(
            "   Wake word: \"{}\", Voice: {}",
            service.config().wake_word,
            service.config().tts_voice
        );
    } else {
        log::info!("Voice service created - set ITHERIS_GROQ_API_KEY or ITHERIS_TTS_PROVIDER=local for voice features");
    }

    Some(service)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_wake_word_detection() {
        let config = VoiceConfig::default();
        let service = VoiceService::new(config).unwrap();

        assert!(service.check_wake_word("Itheris, what's the weather?"));
        assert!(service.check_wake_word("Hey itheris, open the file"));
        assert!(!service.check_wake_word("What's the weather today?"));
    }

    #[test]
    fn test_strip_wake_word() {
        let config = VoiceConfig::default();
        let service = VoiceService::new(config).unwrap();

        assert_eq!(
            service.strip_wake_word("Itheris, what's the weather?"),
            "what's the weather?"
        );
        assert_eq!(
            service.strip_wake_word("Hey itheris open the file"),
            "open the file"
        );
    }

    #[test]
    fn test_config_from_env() {
        std::env::set_var("ITHERIS_VOICE_ENABLED", "true");
        std::env::set_var("ITHERIS_TTS_VOICE", "echo");

        let config = VoiceConfig::from_env();
        assert!(config.enabled);
        assert_eq!(config.tts_voice, "echo");

        std::env::remove_var("ITHERIS_VOICE_ENABLED");
        std::env::remove_var("ITHERIS_TTS_VOICE");
    }
}
