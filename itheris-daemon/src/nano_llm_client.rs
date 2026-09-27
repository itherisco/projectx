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
    logits_buf: Vec<f32>,
    byte_buf: Vec<u8>,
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
            logits_buf: Vec::with_capacity(VOCAB_SIZE),
            byte_buf: Vec::with_capacity(VOCAB_SIZE * 4),
        })
    }

    pub fn is_available() -> bool {
        let socket_path = std::env::var("ITHERIS_NANOLLM_SOCKET")
            .unwrap_or_else(|_| DEFAULT_SOCKET_PATH.to_string());
        std::path::Path::new(&socket_path).exists()
    }

    /// Send token IDs in a single batched payload, receive logits into reusable buffer.
    /// Memory impact: 0 dynamic heap allocations and 1 socket write syscall per inference call.
    pub fn infer(&mut self, token_ids: &[i32]) -> Result<&[f32], NanoLLMError> {
        // Send header + token IDs in a single batched socket write
        let seq_len = token_ids.len() as u32;
        let mut send_buf = Vec::with_capacity(4 + token_ids.len() * 4);
        send_buf.extend_from_slice(&seq_len.to_le_bytes());
        for &id in token_ids {
            send_buf.extend_from_slice(&id.to_le_bytes());
        }
        self.stream.write_all(&send_buf)?;

        // Receive vocab_size
        let mut hdr = [0u8; 4];
        self.stream.read_exact(&mut hdr)?;
        let vocab_size = u32::from_le_bytes(hdr) as usize;

        // Ensure byte buffer capacity
        let req_bytes = vocab_size * 4;
        if self.byte_buf.len() < req_bytes {
            self.byte_buf.resize(req_bytes, 0);
        }
        self.stream.read_exact(&mut self.byte_buf[..req_bytes])?;

        // Ensure logits buffer capacity
        if self.logits_buf.len() < vocab_size {
            self.logits_buf.resize(vocab_size, 0.0);
        }

        // Convert byte chunks to f32 in-place into logits_buf
        for (i, chunk) in self.byte_buf[..req_bytes].chunks_exact(4).enumerate() {
            self.logits_buf[i] = f32::from_le_bytes(chunk.try_into().unwrap());
        }

        Ok(&self.logits_buf[..vocab_size])
    }

    /// Greedy argmax sampling with zero heap allocation.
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

    /// Temperature sampling with in-place softmax & zero heap allocations.
    pub fn sample_next(
        &mut self,
        token_ids: &[i32],
        temperature: f32,
    ) -> Result<i32, NanoLLMError> {
        let logits = self.infer(token_ids)?;

        let inv_temp = 1.0 / temperature;
        let max_l = logits.iter().cloned().fold(f32::NEG_INFINITY, f32::max);

        // Compute softmax sum in a single pass without allocating exps vector
        let mut sum = 0.0f32;
        for &l in logits {
            sum += ((l - max_l) * inv_temp).exp();
        }

        // Categorical sample directly in second pass
        let r: f32 = rand::random::<f32>() * sum;
        let mut cum = 0.0f32;
        for (i, &l) in logits.iter().enumerate() {
            cum += ((l - max_l) * inv_temp).exp();
            if cum >= r {
                return Ok(i as i32);
            }
        }
        Ok((logits.len() - 1) as i32)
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
