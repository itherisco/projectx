//! NanoLLM IPC Client - Rust ↔ Julia Unix Socket
//!
//! Binary protocol:
//!   Rust → Julia: [4 bytes: seq_len as u32 LE] [seq_len × 4 bytes: token_ids as i32 LE]
//!   Julia → Rust: [4 bytes: vocab_size as u32 LE] [vocab_size × 4 bytes: logits as f32 LE]

use std::io::{Read, Write};
use std::os::unix::net::UnixStream;

const DEFAULT_SOCKET_PATH: &str = "/tmp/nanoLLM.sock";
const VOCAB_SIZE: usize = 256;

#[derive(Debug, thiserror::Error)]
pub enum NanoLLMError {
    #[error("Socket not found at {0}. Run 'julia serve.jl' first.")]
    SocketNotFound(String),
    #[error("IO error: {0}")]
    Io(#[from] std::io::Error),
    #[error("Invalid response: expected {0} bytes, got {1}")]
    InvalidResponse(usize, usize),
}

pub struct NanoLLMClient {
    stream: UnixStream,
    #[allow(dead_code)]
    vocab_size: usize,
}

impl NanoLLMClient {
    pub fn connect() -> Result<Self, NanoLLMError> {
        let socket_path = std::env::var("ITHERIS_NANOLLM_SOCKET")
            .unwrap_or_else(|_| DEFAULT_SOCKET_PATH.to_string());

        if !std::path::Path::new(&socket_path).exists() {
            return Err(NanoLLMError::SocketNotFound(socket_path));
        }

        let stream = UnixStream::connect(&socket_path)?;
        Ok(Self {
            stream,
            vocab_size: VOCAB_SIZE,
        })
    }

    pub fn is_available() -> bool {
        let socket_path = std::env::var("ITHERIS_NANOLLM_SOCKET")
            .unwrap_or_else(|_| DEFAULT_SOCKET_PATH.to_string());
        std::path::Path::new(&socket_path).exists()
    }

    /// Send token IDs, receive logits for the next token position.
    pub fn infer(&mut self, token_ids: &[i32]) -> Result<Vec<f32>, NanoLLMError> {
        // Send header: seq_len as u32 LE
        let seq_len = token_ids.len() as u32;
        self.stream.write_all(&seq_len.to_le_bytes())?;

        // Send token IDs as i32 LE
        for &id in token_ids {
            self.stream.write_all(&id.to_le_bytes())?;
        }

        // Receive vocab_size
        let mut hdr = [0u8; 4];
        self.stream.read_exact(&mut hdr)?;
        let vocab_size = u32::from_le_bytes(hdr) as usize;

        // Receive logits
        let mut logit_bytes = vec![0u8; vocab_size * 4];
        self.stream.read_exact(&mut logit_bytes)?;

        let logits: Vec<f32> = logit_bytes
            .chunks_exact(4)
            .map(|b| f32::from_le_bytes(b.try_into().unwrap()))
            .collect();

        Ok(logits)
    }

    /// Greedy argmax sampling
    pub fn greedy_next(&mut self, token_ids: &[i32]) -> Result<i32, NanoLLMError> {
        let logits = self.infer(token_ids)?;
        let next = logits
            .iter()
            .enumerate()
            .max_by(|a, b| a.1.partial_cmp(b.1).unwrap())
            .map(|(i, _)| i as i32)
            .unwrap_or(0);
        Ok(next)
    }

    /// Temperature sampling
    pub fn sample_next(
        &mut self,
        token_ids: &[i32],
        temperature: f32,
    ) -> Result<i32, NanoLLMError> {
        let logits = self.infer(token_ids)?;

        // Apply temperature and softmax
        let max_l = logits.iter().cloned().fold(f32::NEG_INFINITY, f32::max);
        let exps: Vec<f32> = logits
            .iter()
            .map(|&l| ((l - max_l) / temperature).exp())
            .collect();
        let sum: f32 = exps.iter().sum();
        let probs: Vec<f32> = exps.iter().map(|&e| e / sum).collect();

        // Categorical sample
        let r: f32 = rand::random();
        let mut cum = 0f32;
        for (i, &p) in probs.iter().enumerate() {
            cum += p;
            if cum >= r {
                return Ok(i as i32);
            }
        }
        Ok((probs.len() - 1) as i32)
    }

    /// Encode text to token IDs (byte-level)
    pub fn encode(text: &str) -> Vec<i32> {
        text.bytes().map(|b| b as i32).collect()
    }

    /// Decode token IDs to text (byte-level)
    pub fn decode(token_ids: &[i32]) -> String {
        let bytes: Vec<u8> = token_ids.iter().map(|&id| id.clamp(0, 255) as u8).collect();
        String::from_utf8_lossy(&bytes).to_string()
    }

    /// Generate text from prompt
    pub fn generate(
        &mut self,
        prompt: &str,
        max_tokens: usize,
        temperature: f32,
    ) -> Result<String, NanoLLMError> {
        let mut token_ids = Self::encode(prompt);
        let eos_token = 0i32;

        for _ in 0..max_tokens {
            let next_token = if temperature > 0.0 {
                self.sample_next(&token_ids, temperature)?
            } else {
                self.greedy_next(&token_ids)?
            };

            if next_token == eos_token {
                break;
            }

            token_ids.push(next_token);
        }

        Ok(Self::decode(&token_ids))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_encode_decode() {
        let text = "Hello, World!";
        let ids = NanoLLMClient::encode(text);
        let decoded = NanoLLMClient::decode(&ids);
        assert_eq!(text, decoded);
    }
}
