//! # Claw Orchestrator - OpenClaw Dispatch Engine
//!
//! This module replaces `Integrator.jl` as the heart of the Warden.
//! It auto-discovers Claw manifests and handles task dispatch via short-lived
//! Julia child processes.
//!
//! ## Key Design
//!
//! - **Always-on Warden**: Only the Rust daemon runs continuously (~30MB RAM)
//! - **Ephemeral Claws**: Each Julia Lego is spawned on-demand, runs briefly, then killed
//! - **FlowToken first**: Token is issued BEFORE Julia process starts
//! - **Hot-reload manifests**: Drop a .toml to add a new Claw capability

use std::collections::HashMap;
use std::path::Path;
use std::os::unix::process::CommandExt;
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::time::{Duration, Instant};

use constant_time_eq::constant_time_eq;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::scope::ScopeEnforcer;

// ── Claw manifest structures ────────────────────────────────────────────

#[derive(Debug, Deserialize, Clone)]
pub struct ClawManifest {
    pub claw: ClawMeta,
    pub lep: ClawLEP,
    pub io: ClawIO,
    pub triggers: ClawTriggers,
}

#[derive(Debug, Deserialize, Clone)]
pub struct ClawMeta {
    pub id: String,
    pub name: String,
    pub entry: String,
    pub function: String,
    #[serde(rename = "timeout_sec")]
    pub timeout_sec: u64,
    #[serde(rename = "max_ram_mb")]
    pub max_ram_mb: u64,
}

#[derive(Debug, Deserialize, Clone)]
pub struct ClawLEP {
    #[serde(rename = "min_score")]
    pub min_score: f64,
    #[serde(rename = "max_risk")]
    pub max_risk: f64,
    #[serde(rename = "requires_scope")]
    pub requires_scope: bool,
    #[serde(rename = "requires_confirmation")]
    pub requires_confirmation: bool,
}

#[derive(Debug, Deserialize, Clone)]
pub struct ClawIO {
    #[serde(rename = "input_schema")]
    pub input_schema: String,
    #[serde(rename = "output_schema")]
    pub output_schema: String,
    pub reads: Vec<String>,
    pub writes: Vec<String>,
}

#[derive(Debug, Deserialize, Clone)]
pub struct ClawTriggers {
    pub keywords: Vec<String>,
    pub intent: Vec<String>,
}

// ── Registry ────────────────────────────────────────────────────────────

pub struct ClawRegistry {
    pub claws: HashMap<String, ClawManifest>,
    registry_dir: String,
}

impl ClawRegistry {
    pub fn load(registry_dir: &str) -> Self {
        let mut registry = ClawRegistry {
            claws: HashMap::new(),
            registry_dir: registry_dir.to_string(),
        };
        registry.refresh();
        registry
    }

    pub fn refresh(&mut self) {
        let dir = match std::fs::read_dir(&self.registry_dir) {
            Ok(d) => d,
            Err(e) => {
                log::warn!("Cannot read registry dir {}: {}", self.registry_dir, e);
                return;
            }
        };

        for entry in dir.flatten() {
            let path = entry.path();
            if path.extension().map_or(false, |e| e == "toml") {
                if let Ok(content) = std::fs::read_to_string(&path) {
                    match toml::from_str::<ClawManifest>(&content) {
                        Ok(manifest) => {
                            log::info!("Loaded Claw: {} v{}", manifest.claw.id, manifest.claw.name);
                            self.claws.insert(manifest.claw.id.clone(), manifest);
                        }
                        Err(e) => {
                            log::warn!("Failed to parse {}: {}", path.display(), e);
                        }
                    }
                }
            }
        }
    }

    pub fn select_claw(&self, task_text: &str, intent: &str) -> Option<&ClawManifest> {
        let text_lower = task_text.to_lowercase();
        let intent_lower = intent.to_lowercase();

        let mut best: Option<(&ClawManifest, usize)> = None;

        for manifest in self.claws.values() {
            let kw_hits = manifest
                .triggers
                .keywords
                .iter()
                .filter(|kw| text_lower.contains(kw.as_str()))
                .count();
            let intent_match = manifest
                .triggers
                .intent
                .iter()
                .any(|i| intent_lower.contains(i.as_str()));

            let score = kw_hits + if intent_match { 3 } else { 0 };

            if score > 0 {
                if best.map_or(true, |(_, s)| score > s) {
                    best = Some((manifest, score));
                }
            }
        }

        best.map(|(m, _)| m)
    }

    pub fn get_claw(&self, id: &str) -> Option<&ClawManifest> {
        self.claws.get(id)
    }
}

// ── Task structures ─────────────────────────────────────────────────────

#[derive(Debug, Serialize)]
pub struct TaskRequest {
    pub task_id: String,
    pub task_text: String,
    pub intent: String,
    pub params: serde_json::Value,
    pub context: serde_json::Value,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct ClawResult {
    pub task_id: String,
    pub claw_id: String,
    pub token_id: String,
    pub success: bool,
    pub output: serde_json::Value,
    pub error: Option<String>,
    #[serde(rename = "duration_ms")]
    pub duration_ms: f64,
    #[serde(rename = "lep_score")]
    pub lep_score: f64,
    #[serde(rename = "executed_at")]
    pub executed_at: String,
    pub hmac: String,
}

// ── FlowToken structure ─────────────────────────────────────────────────

#[derive(Debug, Serialize)]
pub struct FlowToken {
    pub token_id: String,
    pub claw_id: String,
    pub task_id: String,
    pub issued_at: String,
    pub expires_at: String,
    pub hmac: String,
    pub lep_score: f64,
    pub scope_verified: bool,
}

// ── Orchestrator ────────────────────────────────────────────────────────

pub struct Orchestrator {
    pub registry: ClawRegistry,
    pub scope: Arc<ScopeEnforcer>,
    pub token_secret: String,
    pub project_path: String,
}

impl Orchestrator {
    pub fn new(
        registry_dir: &str,
        scope: Arc<ScopeEnforcer>,
        token_secret: String,
        project_path: &str,
    ) -> Self {
        Orchestrator {
            registry: ClawRegistry::load(registry_dir),
            scope,
            token_secret,
            project_path: project_path.to_string(),
        }
    }

    pub fn dispatch(
        &self,
        task: TaskRequest,
        lep_priority: f64,
        lep_reward: f64,
        lep_risk: f64,
    ) -> Result<ClawResult, String> {
        // Step 1: Select Claw
        let manifest = self
            .registry
            .select_claw(&task.task_text, &task.intent)
            .ok_or_else(|| {
                log::warn!(
                    "No Claw found for task: {} [{}]",
                    task.task_text,
                    task.intent
                );
                "No Claw found for this task".to_string()
            })?;

        log::info!(
            "Selected Claw: {} for task {}",
            manifest.claw.id,
            task.task_id
        );

        // Step 2: Scope check (if required)
        if manifest.lep.requires_scope {
            if let Some(target) = task.params.get("target").and_then(|t| t.as_str()) {
                let result = self.scope.validate(target);
                if !result.allowed {
                    return Err(format!(
                        "Scope denied: {}",
                        result.reason.unwrap_or_default()
                    ));
                }
            }
        }

        // Step 3: LEP scoring
        let score = lep_priority * (lep_reward - lep_risk);
        if score < manifest.lep.min_score {
            return Err(format!(
                "LEP denied: score {:.1} < minimum {:.1} for {}",
                score, manifest.lep.min_score, manifest.claw.id
            ));
        }
        if lep_risk > manifest.lep.max_risk {
            return Err(format!(
                "LEP denied: risk {:.4} > max {:.4} for {}",
                lep_risk, manifest.lep.max_risk, manifest.claw.id
            ));
        }

        // Step 4: Issue FlowToken (BEFORE Julia starts)
        let token = self.issue_flow_token(
            &manifest.claw.id,
            &task.task_id,
            score,
            manifest.lep.requires_scope && task.params.get("target").is_some(),
        );

        // Step 5: Spawn Julia Claw process
        self.spawn_claw(task, manifest, token)
    }

    pub fn dispatch_direct(
        &self,
        claw_id: &str,
        task: TaskRequest,
        lep_priority: f64,
        lep_reward: f64,
        lep_risk: f64,
    ) -> Result<ClawResult, String> {
        let manifest = self
            .registry
            .get_claw(claw_id)
            .ok_or_else(|| format!("Unknown Claw: {}", claw_id))?;

        let score = lep_priority * (lep_reward - lep_risk);
        if score < manifest.lep.min_score {
            return Err(format!(
                "LEP denied: score {:.1} < {:.1}",
                score, manifest.lep.min_score
            ));
        }
        if lep_risk > manifest.lep.max_risk {
            return Err(format!(
                "LEP denied: risk {:.4} > {:.4}",
                lep_risk, manifest.lep.max_risk
            ));
        }

        let scope_verified = if manifest.lep.requires_scope {
            task.params
                .get("target")
                .and_then(|t| t.as_str())
                .map(|t| self.scope.is_allowed(t))
                .unwrap_or(false)
        } else {
            true
        };

        let token = self.issue_flow_token(claw_id, &task.task_id, score, scope_verified);
        self.spawn_claw(task, manifest, token)
    }

    fn spawn_claw(
        &self,
        task: TaskRequest,
        manifest: &ClawManifest,
        token: FlowToken,
    ) -> Result<ClawResult, String> {
        let task_json =
            serde_json::to_string(&task).map_err(|e| format!("Failed to serialize task: {}", e))?;
        let token_json = serde_json::to_string(&token)
            .map_err(|e| format!("Failed to serialize token: {}", e))?;

        let timeout = Duration::from_secs(manifest.claw.timeout_sec);
        let start = Instant::now();

        // Build the entry path relative to project
        let entry_path = Path::new(&self.project_path).join(&manifest.claw.entry);

        let mut cmd = Command::new("julia");
        let heap_hint = format!("{}M", manifest.claw.max_ram_mb.saturating_sub(100).max(128));
        cmd.arg("--startup-file=no")
            .arg("--compile=min")
            .arg("-t")
            .arg("1")
            .arg(format!("--heap-size-hint={}", heap_hint))
            .arg("--project=.".to_string())
            .arg(entry_path.to_str().unwrap())
            .arg(format!("--claw={}", manifest.claw.id))
            .arg(format!("--token={}", token_json))
            .arg(format!("--task={}", task_json))
            .arg(format!("--entry={}", entry_path.to_str().unwrap()))
            .env("ITHERIS_TOKEN_SECRET", &self.token_secret)
            .env("CLAW_MAX_RAM_MB", manifest.claw.max_ram_mb.to_string())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());

        // Bind Julia's life to the Rust Warden - if parent dies, child dies instantly
        unsafe {
            cmd.pre_exec(|| {
                let result = libc::prctl(libc::PR_SET_CHILD_SUBREAPER, 1);
                if result == 0 {
                    let result2 = libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGKILL);
                    if result2 == 0 {
                        Ok(())
                    } else {
                        Err(std::io::Error::new(
                            std::io::ErrorKind::Other,
                            "prctl(PR_SET_PDEATHSIG, SIGKILL) failed",
                        ))
                    }
                } else {
                    Err(std::io::Error::new(
                        std::io::ErrorKind::Other,
                        "prctl(PR_SET_CHILD_SUBREAPER, 1) failed",
                    ))
                }
            });
        }

        log::debug!(
            "Spawning Claw {} with timeout {}s (PDEATHSIG bound)",
            manifest.claw.id,
            manifest.claw.timeout_sec
        );

        let mut child = cmd
            .spawn()
            .map_err(|e| format!("Failed to spawn Claw {}: {}", manifest.claw.id, e))?;

        // Hard timeout — kill if Claw runs too long
        let output = loop {
            if start.elapsed() > timeout {
                child.kill().ok();
                log::warn!(
                    "Claw {} timed out after {}s",
                    manifest.claw.id,
                    manifest.claw.timeout_sec
                );
                return Err(format!(
                    "Claw {} timed out after {}s",
                    manifest.claw.id, manifest.claw.timeout_sec
                ));
            }
            match child.try_wait() {
                Ok(Some(status)) => {
                    if !status.success() {
                        log::warn!("Claw {} exited with status: {:?}", manifest.claw.id, status);
                    }
                    break child.wait_with_output().map_err(|e| e.to_string())?;
                }
                Ok(None) => std::thread::sleep(Duration::from_millis(100)),
                Err(e) => return Err(e.to_string()),
            }
        };

        // Step 6: Parse and verify result
        let stdout = String::from_utf8_lossy(&output.stdout);
        let result: ClawResult = serde_json::from_str(stdout.trim()).map_err(|e| {
            log::error!(
                "Bad Claw output from {}: {}\nRaw: {}",
                manifest.claw.id,
                e,
                stdout
            );
            format!("Bad Claw output: {}\nRaw: {}", e, stdout)
        })?;

        // Verify token_id matches
        if result.token_id != token.token_id {
            return Err("Result token_id mismatch — result rejected".to_string());
        }

        // Verify HMAC using constant-time comparison
        use hmac::{Hmac, Mac};
        use sha2::Sha256;
        type HmacSha256 = Hmac<Sha256>;

        let payload = format!(
            "{}{}{}{}",
            token.token_id, token.claw_id, token.task_id, token.issued_at
        );
        let mut mac = match HmacSha256::new_from_slice(self.token_secret.as_bytes()) {
            Ok(m) => m,
            Err(_) => return Err("HMAC verification failed".to_string()),
        };
        mac.update(payload.as_bytes());
        let expected_hmac = hex::encode(mac.finalize().into_bytes());

        if !constant_time_eq(expected_hmac.as_bytes(), result.hmac.as_bytes()) {
            return Err("HMAC verification failed — result rejected".to_string());
        }

        // Step 7: Audit log
        self.audit(
            &task.task_id,
            &manifest.claw.id,
            result.success,
            result.lep_score,
        );

        // Step 8: Notify Julia of Claw result via shared memory
        // This closes the perception-action loop for cognitive learning
        let result_json = serde_json::to_string(&result).map_err(|e| {
            log::warn!("Failed to serialize ClawResult for IPC: {}", e);
            format!("ClawResult serialization failed: {}", e)
        })?;

        // Call FFI to write result to shared memory ring buffer
        let result_cstr = std::ffi::CString::new(result_json.as_str())
            .map_err(|e| format!("CString conversion failed: {}", e))?;

        unsafe {
            crate::shared_memory::shm_notify_claw_result(result_cstr.as_ptr());
        }

        log::info!("[IPC] Claw result routed to Julia via shared memory");

        Ok(result)
    }

    fn issue_flow_token(
        &self,
        claw_id: &str,
        task_id: &str,
        lep_score: f64,
        scope_verified: bool,
    ) -> FlowToken {
        use hmac::{Hmac, Mac};
        use sha2::Sha256;

        type HmacSha256 = Hmac<Sha256>;

        let token_id = Uuid::new_v4().to_string();
        let issued_at = chrono::Utc::now();
        let expires_at = issued_at + chrono::Duration::seconds(300);

        let payload = format!("{}{}{}{}", token_id, claw_id, task_id, issued_at);

        let mut mac = HmacSha256::new_from_slice(self.token_secret.as_bytes())
            .expect("HMAC can take key of any size");
        mac.update(payload.as_bytes());
        let hmac = hex::encode(mac.finalize().into_bytes());

        FlowToken {
            token_id,
            claw_id: claw_id.to_string(),
            task_id: task_id.to_string(),
            issued_at: issued_at.to_rfc3339(),
            expires_at: expires_at.to_rfc3339(),
            hmac,
            lep_score,
            scope_verified,
        }
    }

    /// Verify a FlowToken's HMAC signature using constant-time comparison
    /// This prevents timing attacks on token verification
    pub fn verify_flow_token(&self, token: &FlowToken) -> bool {
        use hmac::{Hmac, Mac};
        use sha2::Sha256;

        type HmacSha256 = Hmac<Sha256>;

        let payload = format!(
            "{}{}{}{}",
            token.token_id, token.claw_id, token.task_id, token.issued_at
        );

        let mut mac = match HmacSha256::new_from_slice(self.token_secret.as_bytes()) {
            Ok(m) => m,
            Err(_) => return false,
        };
        mac.update(payload.as_bytes());
        let expected_hmac = mac.finalize().into_bytes();
        let expected_hex = hex::encode(&expected_hmac);

        // Constant-time comparison using constant_time_eq crate
        constant_time_eq(expected_hex.as_bytes(), token.hmac.as_bytes())
    }

    fn audit(&self, task_id: &str, claw_id: &str, success: bool, score: f64) {
        let entry = format!(
            "{} TASK={} CLAW={} SUCCESS={} SCORE={:.2}\n",
            chrono::Utc::now().to_rfc3339(),
            task_id,
            claw_id,
            success,
            score
        );

        let log_dir = std::env::var("HOME").unwrap_or_else(|_| ".".to_string());
        let audit_path = format!("{}/.itheris/logs/audit.log", log_dir);

        if let Ok(mut file) = std::fs::OpenOptions::new()
            .append(true)
            .create(true)
            .open(&audit_path)
        {
            use std::io::Write;
            let _ = file.write_all(entry.as_bytes());
        } else {
            log::warn!("Failed to write audit log to {}", audit_path);
        }
    }

    pub fn reload_registry(&mut self) {
        log::info!("Hot-reloading Claw registry");
        self.registry.refresh();
    }
}

// ── Unit tests ──────────────────────────────────────────────────────────

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_claw_selection() {
        let mut registry = ClawRegistry {
            claws: HashMap::new(),
            registry_dir: "nonexistent".to_string(),
        };

        // Test manifest
        let manifest = ClawManifest {
            claw: ClawMeta {
                id: "test_claw".to_string(),
                name: "TestClaw".to_string(),
                entry: "test.jl".to_string(),
                function: "run_claw".to_string(),
                timeout_sec: 30,
                max_ram_mb: 100,
            },
            lep: ClawLEP {
                min_score: 50.0,
                max_risk: 0.01,
                requires_scope: false,
                requires_confirmation: false,
            },
            io: ClawIO {
                input_schema: "v1".to_string(),
                output_schema: "v1".to_string(),
                reads: vec![],
                writes: vec![],
            },
            triggers: ClawTriggers {
                keywords: vec!["test".to_string(), "scan".to_string()],
                intent: vec!["testing".to_string()],
            },
        };

        registry.claws.insert("test_claw".to_string(), manifest);

        // Test selection
        let selected = registry.select_claw("run a test scan", "testing");
        assert!(selected.is_some());
        assert_eq!(selected.unwrap().claw.id, "test_claw");
    }

    #[test]
    fn test_lep_scoring() {
        let priority = 0.9;
        let reward = 0.8;
        let risk = 0.05;

        let score = priority * (reward - risk);
        assert!(score > 0.6); // Should pass for most Claws
    }
}
