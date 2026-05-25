//! # Proactive Scheduler - ITHERIS Cron and Sensor Event System

use chrono::Local;
use serde::Deserialize;
use serde_json::Value;
use std::path::Path;
use std::sync::Arc;
use tokio::io::{AsyncBufReadExt, BufReader};
use tokio::net::UnixListener;
use tokio::sync::Mutex;
use tokio::time::Duration;
use tokio_cron_scheduler::{Job, JobScheduler};
use uuid::Uuid;

use crate::config::config;
use crate::orchestrator::{Orchestrator, TaskRequest};

#[derive(Debug, Clone)]
pub struct SchedulerConfig {
    pub briefing_cron: String,
    pub sensor_sock_path: String,
    pub cpu_temp_threshold: f64,
    pub ambient_scan_interval_sec: u64,
    pub enabled: bool,
}

impl Default for SchedulerConfig {
    fn default() -> Self {
        let cfg = config();
        Self {
            briefing_cron: "0 30 7 * * *".to_string(),
            sensor_sock_path: cfg.sensor_socket_path,
            cpu_temp_threshold: 75.0,
            ambient_scan_interval_sec: 30,
            enabled: true,
        }
    }
}

#[derive(Debug, Deserialize)]
struct SensorMessage {
    #[serde(rename = "type")]
    msg_type: String,
    value: Value,
    #[serde(default)]
    hostname: Option<String>,
    #[serde(default)]
    zone: Option<String>,
}

pub struct ProactiveScheduler {
    config: SchedulerConfig,
    orchestrator: Arc<Mutex<Orchestrator>>,
    known_ips: Arc<Mutex<std::collections::HashSet<String>>>,
}

impl ProactiveScheduler {
    pub fn new(config: SchedulerConfig, orchestrator: Arc<Mutex<Orchestrator>>) -> Self {
        Self {
            config,
            orchestrator,
            known_ips: Arc::new(Mutex::new(std::collections::HashSet::new())),
        }
    }

    pub async fn start(self: Arc<Self>) {
        if !self.config.enabled {
            log::info!("Proactive scheduler disabled in config");
            return;
        }

        log::info!("Proactive scheduler starting");

        let scheduler_self = Arc::clone(&self);
        tokio::spawn(async move {
            if let Err(e) = scheduler_self.run_cron_scheduler().await {
                log::error!("Cron scheduler error: {}", e);
            }
        });

        let sensor_self = Arc::clone(&self);
        tokio::spawn(async move {
            sensor_self.run_sensor_listener().await;
        });

        let heartbeat_self = Arc::clone(&self);
        tokio::spawn(async move {
            heartbeat_self.run_world_model_heartbeat().await;
        });

        log::info!("Proactive scheduler tasks spawned");
    }

    async fn run_cron_scheduler(&self) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        let sched = JobScheduler::new().await?;
        let orch = Arc::clone(&self.orchestrator);
        let cron = self.config.briefing_cron.clone();

        let job = Job::new_async(cron.as_str(), move |_uuid, _lock| {
            let orch = Arc::clone(&orch);
            Box::pin(async move {
                log::info!("Morning briefing triggered by cron scheduler");
                Self::dispatch_briefing(orch).await;
            })
        })?;

        sched.add(job).await?;
        sched.start().await?;

        loop {
            tokio::time::sleep(Duration::from_secs(60)).await;
        }
    }

    async fn dispatch_briefing(orchestrator: Arc<Mutex<Orchestrator>>) {
        let task = TaskRequest {
            task_id: Uuid::new_v4().to_string(),
            task_text: "Generate morning briefing for Badreddine".to_string(),
            intent: "morning_briefing".to_string(),
            params: serde_json::json!({
                "include": [
                    "calendar_today",
                    "pending_goals",
                    "overnight_risk_warnings",
                    "system_health"
                ],
                "addressee": "Badreddine",
                "time_of_day": "morning"
            }),
            context: serde_json::json!({
                "triggered_by": "proactive_scheduler",
                "local_time": Local::now().format("%H:%M").to_string()
            }),
        };

        let score = 0.8 * (0.9 - 0.001);
        if score >= 70.0 {
            match orchestrator.lock().await.dispatch(task, 0.8, 0.9, 0.001) {
                Ok(result) => {
                    log::info!("Morning briefing dispatched: {}", result.task_id);
                }
                Err(e) => {
                    log::warn!("Morning briefing blocked by LEP: {}", e);
                }
            }
        }
    }

    async fn run_sensor_listener(&self) {
        let sock_path = &self.config.sensor_sock_path;

        if Path::new(sock_path).exists() {
            let _ = std::fs::remove_file(sock_path);
        }

        if let Some(parent) = Path::new(sock_path).parent() {
            let _ = std::fs::create_dir_all(parent);
        }

        let listener = match UnixListener::bind(sock_path) {
            Ok(l) => {
                // Set socket permissions to 0660 (owner+group read/write)
                #[cfg(unix)]
                {
                    use std::os::unix::fs::PermissionsExt;
                    if let Ok(metadata) = std::fs::metadata(sock_path) {
                        let mut perms = metadata.permissions();
                        perms.set_mode(0o660);
                        let _ = std::fs::set_permissions(sock_path, perms);
                    }
                }
                l
            }
            Err(e) => {
                log::error!("Cannot bind sensor socket {}: {}", sock_path, e);
                return;
            }
        };

        log::info!("Sensor listener bound at {}", sock_path);

        loop {
            match listener.accept().await {
                Ok((stream, _)) => {
                    let orch_clone = Arc::clone(&self.orchestrator);
                    let ips_clone = Arc::clone(&self.known_ips);
                    let temp_thr = self.config.cpu_temp_threshold;

                    tokio::spawn(async move {
                        let reader = BufReader::new(stream);
                        let mut lines = reader.lines();

                        while let Ok(Some(line)) = lines.next_line().await {
                            if let Ok(msg) = serde_json::from_str::<SensorMessage>(&line) {
                                handle_sensor_event(
                                    msg,
                                    orch_clone.clone(),
                                    ips_clone.clone(),
                                    temp_thr,
                                )
                                .await;
                            }
                        }
                    });
                }
                Err(e) => {
                    log::error!("Sensor socket accept error: {}", e);
                    tokio::time::sleep(Duration::from_secs(1)).await;
                }
            }
        }
    }

    async fn run_world_model_heartbeat(self: Arc<Self>) {
        let mut ticker =
            tokio::time::interval(Duration::from_secs(self.config.ambient_scan_interval_sec));

        loop {
            ticker.tick().await;
            log::debug!("World model heartbeat tick");
        }
    }
}

async fn handle_sensor_event(
    msg: SensorMessage,
    orch: Arc<Mutex<Orchestrator>>,
    known_ips: Arc<Mutex<std::collections::HashSet<String>>>,
    temp_thr: f64,
) {
    match msg.msg_type.as_str() {
        "cpu_temp" => {
            if let Some(temp) = msg.value.as_f64() {
                if temp > temp_thr {
                    if let Ok(f) = std::fs::OpenOptions::new()
                        .create(true)
                        .append(true)
                        .open("/var/log/itheris/blackbox.log")
                    {
                        use std::io::{BufWriter, Write};
                        let mut writer = BufWriter::new(f);
                        let _ = writeln!(writer, "[{}] 🛡️ WARDEN_INTERVENTION - Thermal Panic ({:.1}°C) detected. Throttling Scheduler.", chrono::Utc::now().to_rfc3339(), temp);
                        let _ = writer.flush();
                    }
                    log::warn!(
                        "CPU temperature {}°C exceeds threshold {}°C",
                        temp,
                        temp_thr
                    );
                    if let Ok(mut scheduler) = crate::chronos::CHRONOS.try_write() {
                        scheduler.set_throttle(true);
                    }
                    if let Ok(f) = std::fs::OpenOptions::new()
                        .create(true)
                        .append(true)
                        .open("/var/log/itheris/blackbox.log")
                    {
                        use std::io::{BufWriter, Write};
                        let mut writer = BufWriter::new(f);
                        let _ = writeln!(writer, "[{}] 🛡️ WARDEN_INTERVENTION - Thermal Panic ({:.1}°C) detected. Throttling Scheduler.", chrono::Utc::now().to_rfc3339(), temp);
                        let _ = writer.flush();
                    }
                    if let Ok(mut scheduler) = crate::chronos::CHRONOS.try_write() {
                        scheduler.set_throttle(true);
                    }
                }
            }
        }

        "new_ip" => {
            let ip = msg.value.as_str().unwrap_or("").to_string();
            if ip.is_empty() {
                return;
            }

            let mut known = known_ips.lock().await;
            if known.contains(&ip) {
                return;
            }
            known.insert(ip.clone());
            drop(known);

            log::info!("New IP detected on network: {}", ip);
            let task = TaskRequest {
                task_id: Uuid::new_v4().to_string(),
                task_text: format!("New device appeared on network: {}", ip),
                intent: "recon".to_string(),
                params: serde_json::json!({
                    "target": ip,
                    "hostname": msg.hostname.unwrap_or_else(|| "unknown".into()),
                    "trigger": "new_ip_detected"
                }),
                context: serde_json::json!({
                    "triggered_by": "sensor_event",
                    "sensor_type": "network_discovery"
                }),
            };

            let orch_lock = orch.lock().await;
            let score = 0.9 * (0.8 - 0.008);
            if score >= 70.0 {
                match orch_lock.dispatch(task, 0.9, 0.8, 0.008) {
                    Ok(result) => {
                        log::info!("Recon Claw dispatched: {}", result.task_id);
                    }
                    Err(e) => {
                        log::info!("Recon Claw blocked (scope or LEP): {}", e);
                    }
                }
            }
        }

        "motion" => {
            if let Some(detected) = msg.value.as_bool() {
                let zone = msg.zone.unwrap_or_else(|| "unknown".into());
                if detected {
                    log::info!("Motion detected in zone: {}", zone);
                }
            }
        }

        unknown => {
            log::debug!("Unknown sensor event type: {}", unknown);
        }
    }
}

pub async fn start(config: SchedulerConfig, orchestrator: Arc<Mutex<Orchestrator>>) {
    let scheduler = Arc::new(ProactiveScheduler::new(config, orchestrator));
    scheduler.start().await;
}
