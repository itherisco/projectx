//! Test-only harness: starts production daemon IPC server in an isolated process.
//! Used by IOCAFL integration tests for separate daemon-server process topology.
//! No LIVE/physical/hardware initialization; SIM-only integration via configured broker socket.

use std::sync::Arc;
use itheris::ipc_server::start_ipc_server;
use itheris::kernel::ItherisDaemonKernel;

#[tokio::main]
async fn main() {
    let _ = env_logger::try_init();
    let kernel = Arc::new(ItherisDaemonKernel::new());
    if let Err(e) = start_ipc_server(kernel).await {
        eprintln!("IOCAFL_HARNESS_START_FAILED: {e}");
        std::process::exit(2);
    }
    eprintln!("IOCAFL_HARNESS_READY pid={}", std::process::id());
    loop {
        tokio::time::sleep(std::time::Duration::from_secs(3600)).await;
    }
}
