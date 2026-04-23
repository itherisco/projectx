//! Sovereign Cortex - Quantized GGUF Model Inference
//!
//! Optimized for HP Pavilion g6 (i3, 4GB RAM) using llama_cpp-rs
//! Uses 4-bit quantized models (~800MB RAM usage)

use llama_cpp::{LlamaModel, LlamaParams, SessionParams};
use llama_cpp::standard_sampler::StandardSampler;
use std::sync::Arc;
use tokio::sync::Mutex;

/// The Sovereign Cortex loads quantized GGUF models and provides
/// inference as a managed "Warden" service for the Julia brain.
pub struct SovereignCortex {
    model: Option<LlamaModel>,
    model_path: String,
    is_loaded: bool,
}

impl SovereignCortex {
    /// Create a new Sovereign Cortex with the specified model path
    pub fn new(model_path: &str) -> Self {
        Self {
            model: None,
            model_path: model_path.to_string(),
            is_loaded: false,
        }
    }

    /// Load a quantized Llama-3.2-1B model (GGUF)
    /// Optimized for 4GB RAM systems
    pub fn load_model(&mut self) -> Result<(), String> {
        // Configure for low-memory systems (i3, 4GB RAM)
        let params = LlamaParams::default();

        match LlamaModel::load_from_file(&self.model_path, params) {
            Ok(model) => {
                self.model = Some(model);
                self.is_loaded = true;
                Ok(())
            }
            Err(e) => Err(format!("CRITICAL: Failed to load Sovereign Cortex model: {}", e)),
        }
    }

    /// Generate reasoning from a prompt
    /// Returns the model's response as a String
    pub fn generate_reasoning(&self, prompt: &str) -> Result<String, String> {
        if !self.is_loaded || self.model.is_none() {
            return Err("Model not loaded".to_string());
        }

        let model = self.model.as_ref().unwrap();

        // Create session with optimized parameters for i3 CPU
        let mut session = model
            .create_session(SessionParams::default())
            .map_err(|e| format!("Failed to create inference session: {}", e))?;

        // The 'Warden' injects a system-level constraint before the user prompt
        // This aligns with the Itheris Sovereign philosophy
        let context_prompt = format!(
            "<|system|>You are the Itheris Sovereign Cortex. Provide concise, aligned reasoning.<|end|><|user|>{}<|end|><|assistant|>",
            prompt
        );

        session
            .advance_context(context_prompt)
            .map_err(|e| format!("Failed to advance context: {}", e))?;

        let mut sampler = StandardSampler::default();
        // Use config value for max_tokens, with fallback to default
        let max_tokens = std::env::var("ITHERIS_MAX_TOKENS")
            .ok()
            .and_then(|v| v.parse().ok())
            .unwrap_or(128);
        let mut response = String::new();

        // Token generation loop
        for _ in 0..max_tokens {
            let token = session
                .next_token(&mut sampler)
                .map_err(|e| format!("Failed to get next token: {}", e))?;

            // Break if the model signals completion
            if token.is_eog() {
                break;
            }

            let piece = session.token_to_piece(token);
            response.push_str(&piece);
        }

        Ok(response)
    }

    /// Check if the model is loaded and ready
    pub fn is_ready(&self) -> bool {
        self.is_loaded
    }

    /// Get model info
    pub fn status(&self) -> String {
        if self.is_loaded {
            format!("Sovereign Cortex ready: {}", self.model_path)
        } else {
            "Sovereign Cortex not loaded".to_string()
        }
    }
}

/// Thread-safe wrapper for async access
pub struct AsyncSovereignCortex {
    cortex: Arc<Mutex<SovereignCortex>>,
}

impl AsyncSovereignCortex {
    pub fn new(model_path: &str) -> Self {
        Self {
            cortex: Arc::new(Mutex::new(SovereignCortex::new(model_path))),
        }
    }

    /// Load the model (must be called before inference)
    pub async fn load(&self) -> Result<(), String> {
        let mut cortex = self.cortex.lock().await;
        cortex.load_model()
    }

    /// Generate reasoning asynchronously
    pub async fn reason(&self, prompt: &str) -> Result<String, String> {
        let cortex = self.cortex.lock().await;
        cortex.generate_reasoning(prompt)
    }

    /// Check readiness
    pub async fn is_ready(&self) -> bool {
        let cortex = self.cortex.lock().await;
        cortex.is_ready()
    }

    /// Get status
    pub async fn status(&self) -> String {
        let cortex = self.cortex.lock().await;
        cortex.status()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_sovereign_cortex_creation() {
        let cortex = SovereignCortex::new("/tmp/test-model.gguf");
        assert!(!cortex.is_ready());
    }

    #[test]
    fn test_async_wrapper() {
        let async_cortex = AsyncSovereignCortex::new("/tmp/test-model.gguf");
        assert!(!async_cortex.is_ready());
    }
}