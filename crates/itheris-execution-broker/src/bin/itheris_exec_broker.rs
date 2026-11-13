use itheris_execution_broker::{run_broker_server, BrokerConfig};
use std::env;
use std::path::PathBuf;

#[tokio::main]
async fn main() {
    env_logger::init();
    let cfg_path = env::args().nth(1).map(PathBuf::from).expect("usage: itheris-exec-broker <config.json>");
    let cfg = BrokerConfig::load(&cfg_path).expect("load config");
    if let Err(e) = run_broker_server(cfg).await {
        eprintln!("broker error: {e}");
        std::process::exit(1);
    }
}
