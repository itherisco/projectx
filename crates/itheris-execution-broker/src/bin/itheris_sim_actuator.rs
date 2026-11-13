use itheris_execution_broker::{run_sim_server, SimActuatorConfig};
use std::env;
use std::path::PathBuf;

#[tokio::main]
async fn main() {
    env_logger::init();
    let cfg_path = env::args().nth(1).map(PathBuf::from).expect("usage: itheris-sim-actuator <config.json>");
    let cfg = SimActuatorConfig::load(&cfg_path).expect("load config");
    if let Err(e) = run_sim_server(cfg).await {
        eprintln!("sim actuator error: {e}");
        std::process::exit(1);
    }
}
