// database.rs - Rust Warden Database Initialization
//
// Enforces the unified SQLite schema for zero-allocation perception vectors.
// This runs BEFORE Julia Cortex boots to guarantee schema consistency.

use rusqlite::{params, Connection, Result as SqlResult};
use std::path::PathBuf;
use std::sync::{Arc, RwLock};

const DB_VERSION: i32 = 1;

// ============================================================================
// PERCEPTION VECTOR (12D BLOB - 48 bytes)
// ============================================================================

/// Encodes 12 Float32 values into a 48-byte BLOB for zero-allocation storage
pub fn encode_perception_vector(features: [f32; 12]) -> Vec<u8> {
    bytemuck::cast_slice(&features).to_vec()
}

/// Decodes a 48-byte BLOB back to 12D perception vector (zero-allocation)
pub fn decode_perception_vector(blob: &[u8]) -> [f32; 12] {
    if blob.len() >= 48 {
        bytemuck::cast_slice(blob.try_into().unwrap_or([0u8; 48]))
    } else {
        [0.0; 12]
    }
}

// ============================================================================
// WARDEN-FIRST DATABASE INITIALIZATION
// ============================================================================

pub struct MemoryDatabase {
    pub conn: Arc<RwLock<Connection>>,
    pub db_path: PathBuf,
}

impl MemoryDatabase {
    pub fn new(db_path: impl Into<PathBuf>) -> SqlResult<Self> {
        let db_path = db_path.into();
        if let Some(parent) = db_path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        
        let conn = Connection::open(&db_path)?;
        
        let db = Self {
            conn: Arc::new(RwLock::new(conn)),
            db_path,
        };
        
        db.init_unified_schema()?;
        
        Ok(db)
    }
    
    fn init_unified_schema(&self) -> SqlResult<()> {
        let conn = self.conn.write().unwrap();
        
        // PRAGMA settings for WAL mode and consistency
        conn.execute("PRAGMA journal_mode=WAL", [])?;
        conn.execute("PRAGMA synchronous=NORMAL", [])?;
        conn.execute("PRAGMA foreign_keys=ON", [])?;
        
        // Experience table - unified schema
        conn.execute(
            "CREATE TABLE IF NOT EXISTS experiences (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                timestamp INTEGER NOT NULL,
                intent TEXT NOT NULL,
                raw_context TEXT NOT NULL,
                perception_vector BLOB,
                compacted BOOLEAN DEFAULT 0
            )",
            [],
        )?;
        
        // Stratified memory table (RAG target)
        conn.execute(
            "CREATE TABLE IF NOT EXISTS memory_stratified (
                id TEXT PRIMARY KEY,
                time_start INTEGER NOT NULL,
                time_end INTEGER NOT NULL,
                compressed_summary TEXT NOT NULL,
                semantic_embedding BLOB,
                aggregate_perception BLOB,
                retention_score REAL DEFAULT 1.0,
                compressed_count INTEGER DEFAULT 1,
                category TEXT DEFAULT 'memory',
                compression_level INTEGER DEFAULT 1
            )",
            [],
        )?;
        
        // Learnings table
        conn.execute(
            "CREATE TABLE IF NOT EXISTS learnings (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                timestamp TEXT NOT NULL,
                pattern TEXT NOT NULL UNIQUE,
                context TEXT,
                outcome TEXT,
                confidence REAL DEFAULT 0.5,
                usage_count INTEGER DEFAULT 1
            )",
            [],
        )?;
        
        // Schema version
        conn.execute(
            "CREATE TABLE IF NOT EXISTS schema_version (
                version INTEGER PRIMARY KEY
            )",
            [],
        )?;
        conn.execute(
            "INSERT OR IGNORE INTO schema_version (version) VALUES (?)",
            params![DB_VERSION],
        )?;
        
        // Create indexes
        conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_experiences_timestamp 
             ON experiences(timestamp)",
            [],
        )?;
        
        conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_experiences_compacted 
             ON experiences(compacted, timestamp)",
            [],
        )?;
        
        conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_stratified_retention 
             ON memory_stratified(retention_score DESC)",
            [],
        )?;
        
        conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_learnings_pattern 
             ON learnings(pattern)",
            [],
        )?;
        
        Ok(())
    }
    
    pub fn save_perception_experience(
        &self,
        intent: &str,
        context: &str,
        features: [f32; 12],
    ) -> SqlResult<i64> {
        let conn = self.conn.write().unwrap();
        
        let timestamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs() as i64;
        
        let vec_blob = encode_perception_vector(features);
        
        conn.execute(
            "INSERT INTO experiences (timestamp, intent, raw_context, perception_vector, compacted)
             VALUES (?1, ?2, ?3, ?4, 0)",
            params![timestamp, intent, context, vec_blob],
        )?;
        
        Ok(conn.last_insert_rowid(None))
    }
    
    pub fn get_eligible_memories(&self, threshold_sec: i64, batch_size: i64) -> SqlResult<Vec<MemoryRow>> {
        let conn = self.conn.read().unwrap();
        
        let current_time = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs() as i64;
        let cutoff = current_time - threshold_sec;
        
        let mut stmt = conn.prepare(
            "SELECT id, timestamp, intent, raw_context, perception_vector 
             FROM experiences 
             WHERE compacted = 0 AND timestamp < ? 
             ORDER BY timestamp ASC 
             LIMIT ?"
        )?;
        
        let rows = stmt.query_map([cutoff, batch_size], |row| {
            Ok(MemoryRow {
                id: row.get(0)?,
                timestamp: row.get(1)?,
                intent: row.get(2)?,
                raw_context: row.get(3)?,
                perception_vector: row.get(4)?,
            })
        })?
        .filter_map(|r| r.ok())
        .collect();
        
        Ok(rows)
    }
}

#[derive(Debug)]
pub struct MemoryRow {
    pub id: i64,
    pub timestamp: i64,
    pub intent: String,
    pub raw_context: String,
    pub perception_vector: Vec<u8>,
}

// ============================================================================
// COMPACTION FUNCTIONS
// ============================================================================

pub const COMPACTION_THRESHOLD_SEC: i64 = 7200;
pub const COMPACTION_BATCH_SIZE: i64 = 50;

pub fn trigger_compaction(db: &MemoryDatabase) -> SqlResult<usize> {
    let memories = db.get_eligible_memories(COMPACTION_THRESHOLD_SEC, COMPACTION_BATCH_SIZE)?;
    
    if memories.is_empty() {
        return Ok(0);
    }
    
    // Calculate aggregated values
    let time_start = memories.iter().map(|m| m.timestamp).min().unwrap_or(0);
    let time_end = memories.iter().map(|m| m.timestamp).max().unwrap_or(0);
    
    // Compute mean perception vector
    let agg_perception = {
        let valid_vecs: Vec<[f32; 12]> = memories
            .iter()
            .filter_map(|m| {
                if m.perception_vector.len() >= 48 {
                    Some(decode_perception_vector(&m.perception_vector))
                } else {
                    None
                }
            })
            .collect();
        
        if !valid_vecs.is_empty() {
            let n = valid_vecs.len() as f32;
            let mut mean = [0.0f32; 12];
            for v in &valid_vecs {
                for i in 0..12 {
                    mean[i] += v[i];
                }
            }
            for i in 0..12 {
                mean[i] /= n;
            }
            Some(encode_perception_vector(mean))
        } else {
            Some(vec![0u8; 48])
        }
    };
    
    // Generate summary (placeholder - would call LLM in production)
    let summary = memories
        .iter()
        .take(5)
        .map(|m| m.raw_context.as_str())
        .collect::<Vec<_>>()
        .join("\n---\n");
    
    // Calculate retention score
    let age_hours = (time_end - time_start) as f64 / 3600.0;
    let retention_score = (10.0f64 / age_hours.max(1.0)).min(1.0);
    
    // Insert into stratified table
    let summary_id = format!("epoch_{}_{}", time_start, memories.len());
    
    {
        let conn = db.conn.write().unwrap();
        
        conn.execute(
            "INSERT INTO memory_stratified 
             (id, time_start, time_end, compressed_summary, aggregate_perception, 
              retention_score, compressed_count, category, compression_level)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![
                summary_id,
                time_start,
                time_end,
                summary,
                agg_perception,
                retention_score,
                memories.len() as i64,
                "memory",
                1
            ],
        )?;
        
        // Delete originals
        for m in &memories {
            conn.execute("DELETE FROM experiences WHERE id = ?", params![m.id])?;
        }
    }
    
    Ok(memories.len())
}

// ============================================================================
// SQLITE TYPE CONVERSION FOR BLOB
// ============================================================================

// Enable conversion between Vec<u8> and SQLite BLOB
impl rusqlite::types::FromSql for Vec<u8> {
    fn column_result(value: &rusqlite::Row, idx: usize) -> rusqlite::types::FromSqlResult<Self> {
        value.blob(idx).map(|b| b.to_vec())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    
    #[test]
    fn test_perception_encoding_roundtrip() {
        let original: [f32; 12] = [1.0, 0.5, 0.3, 0.8, 0.2, 0.9, 0.1, 0.4, 0.7, 0.6, 0.0, 1.0];
        let encoded = encode_perception_vector(original);
        assert_eq!(encoded.len(), 48);
        
        let decoded = decode_perception_vector(&encoded);
        for i in 0..12 {
            assert!((decoded[i] - original[i]).abs() < 0.0001);
        }
    }
}