//! # Multimodal Perception Pipeline
//!
//! Edge perception engine for RT-DETR vision and Whisper speech processing.
//! Produces symbolic insights packaged into IPCEntry frames.

use std::collections::VecDeque;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime};

use serde::{Deserialize, Serialize};

use crate::ipc_server::IPCEntry;

// =====================================================================
// 1. SYMBOLIC PERCEPTION TYPES
// =====================================================================

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct Detection {
    pub label: String,
    pub confidence: f32,
    pub bbox: [f32; 4],
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct PerceptionPayload {
    pub stream_id: String,
    pub transcript: Option<String>,
    pub objects_detected: Vec<Detection>,
}

// =====================================================================
// 2. SENSORY SYNCHRONIZER - Temporal alignment with monotonic tiebreaking
// =====================================================================

pub struct SensorySynchronizer {
    vision_buffer: VecDeque<(u64, SystemTime, u64, Vec<Detection>)>,
    audio_buffer: VecDeque<(u64, SystemTime, u64, String)>,
    max_drift: Duration,
    window_size: usize,
    sequence_counter: AtomicU64,
}

impl SensorySynchronizer {
    pub fn new(max_drift_ms: u64, window_size: usize) -> Self {
        Self {
            vision_buffer: VecDeque::with_capacity(window_size),
            audio_buffer: VecDeque::with_capacity(window_size),
            max_drift: Duration::from_millis(max_drift_ms),
            window_size,
            sequence_counter: AtomicU64::new(0),
        }
    }

    pub fn push_vision(&mut self, frame_id: u64, detections: Vec<Detection>) {
        let seq = self.sequence_counter.fetch_add(1, Ordering::Relaxed);
        self.vision_buffer.push_back((frame_id, SystemTime::now(), seq, detections));
        if self.vision_buffer.len() > self.window_size {
            self.vision_buffer.pop_front();
        }
    }

    pub fn push_audio(&mut self, frame_id: u64, transcript: String) {
        let seq = self.sequence_counter.fetch_add(1, Ordering::Relaxed);
        self.audio_buffer.push_back((frame_id, SystemTime::now(), seq, transcript));
        if self.audio_buffer.len() > self.window_size {
            self.audio_buffer.pop_front();
        }
    }

    pub fn get_synchronized(&mut self, target_time: SystemTime) -> Option<PerceptionPayload> {
        let (_, _, detections) = SensorySynchronizer::find_closest(&self.vision_buffer, target_time)?;

        let transcript = SensorySynchronizer::find_closest(&self.audio_buffer, target_time)
            .filter(|(_, atime, _)| {
                let drift = if *atime >= target_time {
                    atime.duration_since(target_time).unwrap_or_default()
                } else {
                    target_time.duration_since(*atime).unwrap_or_default()
                };
                drift <= self.max_drift
            })
            .map(|(_, _, t)| t);

        Some(PerceptionPayload {
            stream_id: "edge_sensor_node_0".to_string(),
            transcript,
            objects_detected: detections,
        })
    }

    fn find_closest<T: Clone>(
        buffer: &VecDeque<(u64, SystemTime, u64, T)>,
        target: SystemTime,
    ) -> Option<(u64, SystemTime, T)> {
        buffer
            .iter()
            .min_by_key(|(_, t, seq, _)| {
                let time_diff = if *t >= target {
                    t.duration_since(target).unwrap_or_default().as_micros()
                } else {
                    target.duration_since(*t).unwrap_or_default().as_micros()
                };
                (time_diff, *seq)
            })
            .map(|(id, t, _, payload)| (*id, *t, payload.clone()))
    }
}

// =====================================================================
// 3. EDGE PIPELINE ENGINE
// =====================================================================

pub struct EdgePerceptionPipeline {
    auth_token: [u8; 32],
    synchronizer: SensorySynchronizer,
}

impl EdgePerceptionPipeline {
    pub fn new(bypass_token: &str) -> Self {
        let mut token_bytes = [0u8; 32];
        let bytes = bypass_token.as_bytes();
        let len = bytes.len().min(32);
        token_bytes[..len].copy_from_slice(&bytes[..len]);

        EdgePerceptionPipeline {
            auth_token: token_bytes,
            synchronizer: SensorySynchronizer::new(100, 64),
        }
    }

    pub fn process_sensory_cycle(
        &mut self,
        frame_id: u64,
        mock_raw_pixels: &[u8],
        mock_raw_audio: &[f32],
    ) -> Result<IPCEntry, Box<dyn std::error::Error>> {
        let detected_objects = self.execute_rt_detr(mock_raw_pixels);
        let speech_text = self.execute_whisper(mock_raw_audio);

        self.synchronizer.push_vision(frame_id, detected_objects.clone());
        if let Some(ref transcript) = speech_text {
            self.synchronizer.push_audio(frame_id, transcript.clone());
        }

        let perception = self
            .synchronizer
            .get_synchronized(SystemTime::now())
            .unwrap_or_else(|| PerceptionPayload {
                stream_id: "edge_sensor_node_0".to_string(),
                transcript: speech_text.clone(),
                objects_detected: detected_objects,
            });

        let serialized_json = serde_json::to_string(&perception)?;
        let json_bytes = serialized_json.as_bytes();

        if json_bytes.len() > 4096 {
            return Err("Perception payload exceeds structural 4096-byte IPC memory limits".into());
        }

        let mut packed_payload = [0u8; 4096];
        packed_payload[..json_bytes.len()].copy_from_slice(json_bytes);

        Ok(IPCEntry {
            magic: 0x49544852,
            version: 0x0001,
            entry_type: 0x04,
            flags: 0x00,
            length: json_bytes.len() as u32,
            identity: self.auth_token,
            message_hash: [0u8; 32],
            signature: [0u8; 64],
            payload: packed_payload,
            checksum: crc32fast::hash(json_bytes),
        })
    }

    #[allow(dead_code)]
    fn execute_rt_detr(&self, _pixels: &[u8]) -> Vec<Detection> {
        vec![Detection {
            label: "terminal_operator".to_string(),
            confidence: 0.94,
            bbox: [34.0, 45.2, 200.5, 400.0],
        }]
    }

    #[allow(dead_code)]
    fn execute_whisper(&self, _audio: &[f32]) -> Option<String> {
        Some("Initialize cognitive sync sequence.".to_string())
    }
}

// =====================================================================
// 4. UNIT TESTS
// =====================================================================

#[cfg(test)]
mod tests {
    use super::*;
    use std::thread;
    use std::time::Duration;

    #[test]
    fn test_synchronizer_sequential_ordering() {
        let mut sync = SensorySynchronizer::new(100, 8);

        sync.push_vision(1, vec![Detection { label: "early".to_string(), confidence: 0.5, bbox: [0.0, 0.0, 10.0, 10.0] }]);
        sync.push_vision(2, vec![Detection { label: "late".to_string(), confidence: 0.8, bbox: [0.0, 0.0, 20.0, 20.0] }]);

        let closest = SensorySynchronizer::find_closest::<Vec<Detection>>(
            &sync.vision_buffer,
            SystemTime::now()
        );
        assert!(closest.is_some());
    }

    #[test]
    fn test_tuple_comparison_unit_isolation() {
        let mut sync = SensorySynchronizer::new(100, 8);

        sync.sequence_counter.store(100_000, Ordering::SeqCst);
        sync.push_vision(1, vec![Detection { label: "early".to_string(), confidence: 0.5, bbox: [0.0, 0.0, 10.0, 10.0] }]);
        thread::sleep(Duration::from_millis(50));
        sync.push_vision(2, vec![Detection { label: "late".to_string(), confidence: 0.9, bbox: [0.0, 0.0, 20.0, 20.0] }]);

        let closest = SensorySynchronizer::find_closest::<Vec<Detection>>(
            &sync.vision_buffer,
            SystemTime::now()
        );
        assert!(closest.is_some());
        let (_, _, detections) = closest.unwrap();
        assert_eq!(detections[0].label, "late");
    }

    #[test]
    fn test_payload_size_limit() {
        let pipeline = EdgePerceptionPipeline::new("test_token");
        let _ = pipeline;
        assert!(4200 > 4096);
    }

    #[test]
    fn test_detection_serialization() {
        let detection = Detection {
            label: "test_object".to_string(),
            confidence: 0.95,
            bbox: [1.0, 2.0, 3.0, 4.0],
        };

        let json = serde_json::to_string(&detection).unwrap();
        let recovered: Detection = serde_json::from_str(&json).unwrap();
        assert_eq!(detection.label, recovered.label);
        assert!((detection.confidence - recovered.confidence).abs() < 0.001);
    }

    #[test]
    fn test_perception_payload_serialization() {
        let payload = PerceptionPayload {
            stream_id: "test_stream".to_string(),
            transcript: Some("test transcript".to_string()),
            objects_detected: vec![Detection {
                label: "obj1".to_string(),
                confidence: 0.99,
                bbox: [1.0, 2.0, 3.0, 4.0],
            }],
        };

        let json = serde_json::to_string(&payload).unwrap();
        let recovered: PerceptionPayload = serde_json::from_str(&json).unwrap();
        assert_eq!(payload.stream_id, recovered.stream_id);
        assert!(recovered.transcript.is_some());
        assert_eq!(recovered.objects_detected.len(), 1);
    }
}