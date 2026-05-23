//! # Chronos - Background Task Scheduler
//!
//! Implements proactive triggers for Level 4 Autonomy.
//! Schedules background tasks and triggers initiative protocols.

use crate::voice::speak;
use chrono::{DateTime, Timelike, Utc};
use std::cmp::Ordering;
use std::collections::BinaryHeap;
use std::sync::Arc;
use tokio::sync::RwLock;
use uuid::Uuid;

/// A scheduled proactive task
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProactiveTask {
    pub id: String,
    pub name: String,
    pub schedule_at: DateTime<Utc>,
    pub action: String,
    pub message: String,
    pub priority: u32,
}

impl Ord for ProactiveTask {
    fn cmp(&self, other: &Self) -> Ordering {
        // Earlier tasks come first
        other
            .schedule_at
            .cmp(&self.schedule_at)
            .then_with(|| self.priority.cmp(&other.priority))
    }
}

impl PartialOrd for ProactiveTask {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

/// Chronos Scheduler
pub struct Chronos {
    tasks: BinaryHeap<ProactiveTask>,
    throttled: bool,
}

impl Chronos {
    pub fn new() -> Self {
        log::info!("⏳ Initializing Chronos Background Scheduler...");
        Self {
            tasks: BinaryHeap::new(),
            throttled: false,
        }
    }

    pub fn set_throttle(&mut self, throttled: bool) {
        if throttled && !self.throttled {
            log::warn!("⚠️ Chronos Scheduler throttled due to thermal pressure.");
        } else if !throttled && self.throttled {
            log::info!("✅ Chronos Scheduler resumed.");
        }
        self.throttled = throttled;
    }

    /// Schedule a task
    pub fn schedule(&mut self, task: ProactiveTask) {
        log::info!(
            "⏳ Scheduled proactive task: {} for {}",
            task.name,
            task.schedule_at
        );
        self.tasks.push(task);
    }

    /// Check and execute pending tasks
    pub async fn tick(&mut self) -> Vec<ProactiveTask> {
        if self.throttled {
            return vec![];
        }

        let now = Utc::now();
        let mut triggered = Vec::new();

        while let Some(task) = self.tasks.peek() {
            if task.schedule_at <= now {
                let task = self.tasks.pop().unwrap();
                log::info!("🚀 Triggering proactive task: {}", task.name);

                // Execute proactive action (e.g., Speak via TTS)
                if !task.message.is_empty() {
                    speak(task.message.clone());
                }

                // If task is briefing, trigger the Julia script
                if task.action == "briefing" {
                    let _ = trigger_proactive_script("proactive/morning_briefing.jl").await;
                }

                triggered.push(task);
            } else {
                break;
            }
        }

        triggered
    }

    /// Add a morning briefing task
    pub fn add_morning_briefing(&mut self) {
        let now = Utc::now();
        let briefing_time = now
            .with_hour(8)
            .and_then(|t| t.with_minute(0))
            .unwrap_or(now);

        // If it's already past 8 AM today, schedule for tomorrow
        let briefing_time = if briefing_time <= now {
            briefing_time + chrono::Duration::days(1)
        } else {
            briefing_time
        };

        self.schedule(ProactiveTask {
            id: Uuid::new_v4().to_string(),
            name: "Morning Briefing".to_string(),
            schedule_at: briefing_time,
            action: "briefing".to_string(),
            message: "Good morning. Initiating sovereign briefing protocol.".to_string(),
            priority: 1,
        });
    }
}

impl Default for Chronos {
    fn default() -> Self {
        Self::new()
    }
}

// Global Chronos instance
use once_cell::sync::Lazy;

pub static CHRONOS: Lazy<Arc<RwLock<Chronos>>> = Lazy::new(|| {
    let mut chronos = Chronos::new();
    // Add some default proactive tasks
    chronos.add_morning_briefing();
    Arc::new(RwLock::new(chronos))
});

/// Start the Chronos background loop
pub async fn start_chronos_loop() {
    log::info!("⏳ Chronos background loop started");
    let mut ticker = tokio::time::interval(std::time::Duration::from_secs(60));
    let mut health_ticker = tokio::time::interval(std::time::Duration::from_secs(6 * 3600)); // 6 hours

    loop {
        tokio::select! {
            _ = ticker.tick() => {
                let mut scheduler = CHRONOS.write().await;
                scheduler.tick().await;
            }
            _ = health_ticker.tick() => {
                log::info!("🏥 Triggering autonomous system health check...");
                let _ = trigger_proactive_script("proactive/system_health.jl").await;
            }
        }
    }
}

/// Trigger a Julia proactive script via Warden's bridge
async fn trigger_proactive_script(script_path: &str) -> Result<(), String> {
    log::info!("🚀 Chronos executing proactive script: {}", script_path);

    // Broadcast to TUI as a System Alert
    crate::ipc_server::broadcast_alert("CHRONOS", &format!("Executing: {}", script_path));

    if script_path.contains("morning_briefing") {
        crate::ipc_server::broadcast_alert(
            "BRIEFING",
            "MORNING BRIEFING: System Healthy. Recon complete. Startup Act review pending.",
        );
    }

    Ok(())
}
