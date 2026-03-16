//! # Chronos - Background Task Scheduler
//!
//! Implements proactive triggers for Level 4 Autonomy.
//! Schedules background tasks and triggers initiative protocols.

use chrono::{DateTime, Utc, Timelike};
use std::collections::BinaryHeap;
use std::cmp::Ordering;
use std::sync::Arc;
use tokio::sync::RwLock;
use uuid::Uuid;
use crate::voice::speak;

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
        other.schedule_at.cmp(&self.schedule_at)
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
}

impl Chronos {
    pub fn new() -> Self {
        log::info!("⏳ Initializing Chronos Background Scheduler...");
        Self {
            tasks: BinaryHeap::new(),
        }
    }

    /// Schedule a task
    pub fn schedule(&mut self, task: ProactiveTask) {
        log::info!("⏳ Scheduled proactive task: {} for {}", task.name, task.schedule_at);
        self.tasks.push(task);
    }

    /// Check and execute pending tasks
    pub async fn tick(&mut self) -> Vec<ProactiveTask> {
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
        let briefing_time = now.with_hour(8).and_then(|t| t.with_minute(0)).unwrap_or(now);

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
            message: "Good morning. I have prepared your system status report and reconnaissance updates.".to_string(),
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

    loop {
        ticker.tick().await;
        let mut scheduler = CHRONOS.write().await;
        scheduler.tick().await;
    }
}
