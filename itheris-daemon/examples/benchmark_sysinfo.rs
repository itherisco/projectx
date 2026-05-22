use std::time::Instant;
use sysinfo::System;

fn main() {
    let iterations = 1000;

    // Benchmark repeated initialization
    let start = Instant::now();
    for _ in 0..iterations {
        let mut sys = System::new();
        sys.refresh_memory();
        let _used = sys.used_memory();
    }
    let duration_init = start.elapsed();
    println!("Repeated initialization ({} iterations): {:?}", iterations, duration_init);
    println!("Average per iteration: {:?}", duration_init / iterations as u32);

    // Benchmark reuse
    let start = Instant::now();
    let mut sys = System::new();
    for _ in 0..iterations {
        sys.refresh_memory();
        let _used = sys.used_memory();
    }
    let duration_reuse = start.elapsed();
    println!("Reusing instance ({} iterations): {:?}", iterations, duration_reuse);
    println!("Average per iteration: {:?}", duration_reuse / iterations as u32);

    let speedup = duration_init.as_secs_f64() / duration_reuse.as_secs_f64();
    println!("Speedup factor: {:.2}x", speedup);
}
