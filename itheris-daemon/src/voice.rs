use std::process::{Command, Stdio};
use std::thread;
use std::io::Write;

pub fn speak(text: String) {
    // Spawn in a background thread so the kernel doesn't freeze while talking
    thread::spawn(move || {
        println!("[KERNEL VOICE] Speaking: {}", text);

        // 1. Start the Piper process (optional - gracefully handle if not installed)
        let mut piper = match Command::new("./models/piper")
            .arg("--model")
            .arg("./models/en_US-lessac-medium.onnx")
            .arg("--output_raw")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
        {
            Ok(p) => p,
            Err(_) => {
                eprintln!("[KERNEL VOICE] Piper TTS not available, skipping audio output");
                return;
            }
        };

        // 2. Write the text into Piper's standard input
        if let Some(mut stdin) = piper.stdin.take() {
            if let Err(e) = stdin.write_all(text.as_bytes()) {
                eprintln!("[KERNEL VOICE ERROR] Failed to write to Piper: {}", e);
                return;
            }
        }

        // 3. Pipe Piper's raw audio output directly into Lubuntu's 'aplay'
        if let Some(stdout) = piper.stdout.take() {
            match Command::new("aplay")
                .arg("-r")
                .arg("22050") // Sample rate matches the Piper model
                .arg("-f")
                .arg("S16_LE")
                .arg("-t")
                .arg("raw")
                .arg("-")
                .stdin(stdout)
                .output()
            {
                Ok(_) => (),
                Err(e) => eprintln!("[KERNEL VOICE ERROR] Failed to play audio via ALSA: {}", e),
            }
        }
    });
}
