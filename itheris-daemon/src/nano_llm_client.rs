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
    /// Reusable serialization buffer to batch header + token IDs into 1 write syscall
    write_buf: Vec<u8>,
    /// Reusable byte buffer for reading raw logit bytes
    byte_buf: Vec<u8>,
    /// Reusable float buffer for decoded logits
    logits_buf: Vec<f32>,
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
            write_buf: Vec::with_capacity(1024),
            byte_buf: Vec::with_capacity(VOCAB_SIZE * 4),
            logits_buf: Vec::with_capacity(VOCAB_SIZE),
        })
    }

    pub fn is_available() -> bool {
        let socket_path = std::env::var("ITHERIS_NANOLLM_SOCKET")
            .unwrap_or_else(|_| DEFAULT_SOCKET_PATH.to_string());
        std::path::Path::new(&socket_path).exists()
    }

    /// Send token IDs, receive logits for the next token position.
    /// METABOLIC OPTIMIZATION: Batches header and token IDs into a single write call
    /// (reducing syscalls from N+1 to 1) and reuses internal byte/float buffers to eliminate
    /// dynamic heap allocations on every autoregressive inference step.
    pub fn infer(&mut self, token_ids: &[i32]) -> Result<&[f32], NanoLLMError> {
        let seq_len = token_ids.len() as u32;

        // Batch header (4 bytes) + token IDs (seq_len * 4 bytes) into a single write buffer
        self.write_buf.clear();
        self.write_buf.reserve(4 + token_ids.len() * 4);
        self.write_buf.extend_from_slice(&seq_len.to_le_bytes());
        for &id in token_ids {
            self.write_buf.extend_from_slice(&id.to_le_bytes());
        }

        // Single write syscall across Unix socket
        self.stream.write_all(&self.write_buf)?;

        // Receive vocab_size (4 bytes)
        let mut hdr = [0u8; 4];
        self.stream.read_exact(&mut hdr)?;
        let vocab_size = u32::from_le_bytes(hdr) as usize;

        // Re-use pre-allocated byte buffer
        let needed_bytes = vocab_size * 4;
        self.byte_buf.resize(needed_bytes, 0);
        self.stream.read_exact(&mut self.byte_buf)?;

        // Re-use pre-allocated float buffer
        self.logits_buf.resize(vocab_size, 0.0);
        for (i, chunk) in self.byte_buf.chunks_exact(4).enumerate() {
            self.logits_buf[i] = f32::from_le_bytes(chunk.try_into().unwrap());
        }

        Ok(&self.logits_buf)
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
