use std::fs;
use std::io::{BufRead, BufReader};

pub struct PerceptionCollector;

impl PerceptionCollector {
    pub fn get_recent_commands(count: usize) -> Vec<String> {
        let mut commands = Vec::new();
        let home = std::env::var("HOME").unwrap_or_else(|_| ".".to_string());

        let history_files = vec![
            format!("{}/.bash_history", home),
            format!("{}/.zsh_history", home),
        ];

        for path in history_files {
            if let Ok(file) = fs::File::open(&path) {
                let reader = BufReader::new(file);
                let lines: Vec<String> = reader.lines()
                    .filter_map(|l| l.ok())
                    .collect();

                let start = lines.len().saturating_sub(count);
                commands.extend(lines[start..].iter().cloned());
                if !commands.is_empty() { break; }
            }
        }
        commands
    }

    pub fn get_active_window_title() -> String {
        // Robust detection for Lubuntu/X11
        let output = std::process::Command::new("xdotool")
            .arg("getactivewindow")
            .arg("getwindowname")
            .output();

        if let Ok(out) = output {
            let title = String::from_utf8_lossy(&out.stdout).trim().to_string();
            if !title.is_empty() {
                return title;
            }
        }

        // Fallback: Check /proc/self/stat to see what session we are in
        // but for this mission, xdotool is the expected primary path.
        "Lubuntu Desktop".to_string()
    }
}
