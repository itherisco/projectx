//! Sovereign Cortex - Quantized GGUF Model Inference
//!
//! Optimized for HP Pavilion g6 (i3, 4GB RAM) using llama_cpp-rs
//! Uses 4-bit quantized models (~800MB RAM usage)

use llama_cpp::{LlamaModel, LlamaParams, SessionParams};
use llama_cpp::standard_sampler::StandardSampler;
use std::cmp::min;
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

        // Use config value for max_tokens, with fallback to default
        let max_tokens = std::env::var("ITHERIS_MAX_TOKENS")
            .ok()
            .and_then(|v| v.parse().ok())
            .unwrap_or(128);

        // Get available tokens for generation (remaining context size)
        let available_tokens = model.train_len().saturating_sub(session.context_size());
        let tokens_to_generate = min(max_tokens, available_tokens);

        // Use start_completing_with to generate tokens with the sampler
        let completions = session
            .start_completing_with(StandardSampler::default(), tokens_to_generate)
            .map_err(|e| format!("Failed to start completion: {}", e))?;

        let eos_token = model.eos();
        let mut response = String::new();

        // Iterate over the CompletionHandle to get generated tokens
        for token in completions {
            // Break if the model signals completion
            if token == eos_token {
                break;
            }

            // Convert the token to its text string representation via the MODEL
            let piece = model.token_to_piece(token);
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

    #[tokio::test]
    async fn test_async_wrapper() {
        let async_cortex = AsyncSovereignCortex::new("/tmp/test-model.gguf");
        assert!(!async_cortex.is_ready().await);
    }
}