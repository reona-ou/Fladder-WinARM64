#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod engine;
mod win32;

use std::env;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{self, Command};
use std::time::Duration;

use engine::{
    atomic_swap_with_rollback, extract_zip_to_staging, parse_args, validate_staged_payload,
    UpdateConfig, BACKUP_DIR_NAME, STAGING_DIR_NAME,
};

struct Logger {
    file: Option<fs::File>,
}

impl Logger {
    fn open(log_path: &Path) -> Self {
        if let Some(parent) = log_path.parent() {
            let _ = fs::create_dir_all(parent);
        }
        let file = OpenOptions::new()
            .create(true)
            .append(true)
            .open(log_path)
            .ok();
        Self { file }
    }

    fn log(&mut self, line: &str) {
        eprintln!("{line}");
        if let Some(f) = self.file.as_mut() {
            let _ = writeln!(f, "{line}");
        }
    }
}

fn run(cfg: &UpdateConfig, logger: &mut Logger) -> Result<(), String> {
    logger.log(&format!(
        "Starting Fladder ARM64 update: app_dir={}, zip={}, pid={}",
        cfg.app_dir.display(),
        cfg.zip_path.display(),
        cfg.pid
    ));

    if !cfg.app_dir.is_dir() {
        return Err(format!(
            "Application directory does not exist: {}",
            cfg.app_dir.display()
        ));
    }

    if cfg.pid != 0 {
        logger.log(&format!(
            "Waiting up to {}s for PID {} to exit...",
            cfg.timeout_secs, cfg.pid
        ));
        win32::wait_for_pid_exit(cfg.pid, Duration::from_secs(cfg.timeout_secs))?;
        logger.log("Main process exited.");
    }

    let staging_dir = cfg.app_dir.join(STAGING_DIR_NAME);
    let backup_dir = cfg.app_dir.join(BACKUP_DIR_NAME);

    logger.log("Extracting update archive to staging directory...");
    let payload_root = extract_zip_to_staging(&cfg.zip_path, &staging_dir, &cfg.exe_name)?;

    logger.log(&format!(
        "Validating staged payload at {}...",
        payload_root.display()
    ));
    validate_staged_payload(&payload_root, &cfg.exe_name)?;

    logger.log("Swapping files atomically (with automatic rollback on error)...");
    atomic_swap_with_rollback(&cfg.app_dir, &payload_root, &staging_dir, &backup_dir)?;
    logger.log("Swap complete.");

    // Best-effort cleanup of downloaded zip payload
    if let Err(e) = fs::remove_file(&cfg.zip_path) {
        logger.log(&format!(
            "Warning: could not delete archive {}: {e}",
            cfg.zip_path.display()
        ));
    }

    if cfg.launch_after {
        let exe_path = cfg.app_dir.join(&cfg.exe_name);
        logger.log(&format!("Launching updated app: {} --updated", exe_path.display()));
        Command::new(&exe_path)
            .arg("--updated")
            .current_dir(&cfg.app_dir)
            .spawn()
            .map_err(|e| format!("Update succeeded, but failed to restart {}: {e}", exe_path.display()))?;
    }

    logger.log("Update finished successfully.");
    Ok(())
}

fn default_log_path(args: &[String]) -> PathBuf {
    if let Some(pos) = args.iter().position(|a| a == "--zip") {
        if let Some(zip) = args.get(pos + 1) {
            if let Some(parent) = Path::new(zip).parent() {
                return parent.join("updater.log");
            }
        }
    }
    env::temp_dir().join("FladderUpdate").join("updater.log")
}

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    let mut logger = Logger::open(&default_log_path(&args));

    let cfg = match parse_args(&args) {
        Ok(c) => c,
        Err(e) => {
            logger.log(&format!("Argument error: {e}"));
            win32::show_error_dialog("Fladder Update Error", &e);
            process::exit(2);
        }
    };

    if let Err(e) = run(&cfg, &mut logger) {
        logger.log(&format!("Update failed: {e}"));
        win32::show_error_dialog(
            "Fladder Update Failed",
            &format!("{e}\n\nLog file: {}", default_log_path(&args).display()),
        );
        process::exit(1);
    }
}
