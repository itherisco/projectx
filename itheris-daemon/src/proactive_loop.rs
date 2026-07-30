use std::sync::Arc;
use tokio::sync::mpsc;
use tokio::time::{self, Duration};

use crate::kernel::ItherisDaemonKernel;

#[derive(Debug, Clone)]
pub enum SystemAction {
    Suggest(String),
    HibernateNonEssential,
    TriggerDiagnostic,
    Idle,
}

pub struct ProactiveEventLoop {
    kernel: Arc<ItherisDaemonKernel>,
    action_tx: mpsc::Sender<SystemAction>,
    tick_rate: Duration,
}

impl ProactiveEventLoop {
    pub fn new(
        kernel: Arc<ItherisDaemonKernel>,
        action_tx: mpsc::Sender<SystemAction>,
    ) -> Self {
        Self {
            kernel,
            action_tx,
            tick_rate: Duration::from_secs(5),
        }
    }

    pub fn start(self) {
        tokio::spawn(async move {
            let mut timer = time::interval(self.tick_rate);

            loop {
                timer.tick().await;

                let energy = self.kernel.get_current_energy().await;
                if energy < 0.1 {
                    continue;
                }

                // Metabolic Optimization: Reuse the shared locked global static instance to measure CPU usage.
                // Re-creating a `sysinfo::System` instance locally in every loop allocates heap memory (~15MB overhead),
                // whereas reusing the centralized `GLOBAL_SYSTEM` singleton drops heap churn to zero.
                // Furthermore, `sysinfo` calculates CPU percentages by taking the delta of CPU ticks over time;
                // reusing the global instance provides continuous tracking, guaranteeing accurate measurement.
                let avg_load = {
                    let mut sys = crate::GLOBAL_SYSTEM.lock();
                    sys.refresh_cpu_usage();
                    let cpus = sys.cpus();
                    if cpus.is_empty() {
                        0.0f32
                    } else {
                        cpus.iter().map(|c| c.cpu_usage()).sum::<f32>() / cpus.len() as f32
                    }
                };

                let action = if avg_load > 90.0 {
                    SystemAction::Suggest("Critical load detected (>90%). Suggesting Cognitive Orchestrator scales back.".into())
                } else if avg_load > 80.0 {
                    SystemAction::HibernateNonEssential
                } else if energy > 0.8 && avg_load < 20.0 {
                    SystemAction::TriggerDiagnostic
                } else {
                    SystemAction::Idle
                };

                if !matches!(action, SystemAction::Idle) {
                    if let Err(e) = self.action_tx.send(action).await {
                        log::error!("Kernel action channel dropped: {}", e);
                    }
                }
            }
        });
    }
}