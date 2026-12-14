use std::fs::{self, File};
use std::io;
use std::path::{Path, PathBuf};
use std::thread;
use std::time::Duration;
use zip::ZipArchive;

pub const STAGING_DIR_NAME: &str = ".update_staging";
pub const BACKUP_DIR_NAME: &str = ".update_backup";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UpdateConfig {
    pub app_dir: PathBuf,
    pub zip_path: PathBuf,
    pub pid: u32,
    pub exe_name: String,
    pub timeout_secs: u64,
    pub launch_after: bool,
}

pub fn parse_args(args: &[String]) -> Result<UpdateConfig, String> {
    let mut app_dir: Option<PathBuf> = None;
    let mut zip_path: Option<PathBuf> = None;
    let mut pid: u32 = 0;
    let mut exe_name = String::from("fladder.exe");
    let mut timeout_secs: u64 = 15;
    let mut launch_after = true;

    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--app-dir" => {
                i += 1;
                app_dir = Some(PathBuf::from(
                    args.get(i).ok_or("--app-dir requires a value")?,
                ));
            }
            "--zip" => {
                i += 1;
                zip_path = Some(PathBuf::from(args.get(i).ok_or("--zip requires a value")?));
            }
            "--pid" => {
                i += 1;
                let raw = args.get(i).ok_or("--pid requires a value")?;
                pid = raw
                    .parse::<u32>()
                    .map_err(|e| format!("Invalid --pid '{raw}': {e}"))?;
            }
            "--exe" => {
                i += 1;
                exe_name = args.get(i).ok_or("--exe requires a value")?.clone();
            }
            "--timeout-secs" => {
                i += 1;
                let raw = args.get(i).ok_or("--timeout-secs requires a value")?;
                timeout_secs = raw
                    .parse::<u64>()
                    .map_err(|e| format!("Invalid --timeout-secs '{raw}': {e}"))?;
            }
            "--no-launch" => {
                launch_after = false;
            }
            unknown => {
                return Err(format!("Unknown argument: {unknown}"));
            }
        }
        i += 1;
    }

    Ok(UpdateConfig {
        app_dir: app_dir.ok_or("Missing required argument: --app-dir")?,
        zip_path: zip_path.ok_or("Missing required argument: --zip")?,
        pid,
        exe_name,
        timeout_secs,
        launch_after,
    })
}

/// Extracts `zip_path` into `staging_dir` safely and returns the effective payload root.
/// If the archive wraps everything in a single top-level directory containing `exe_name`,
/// that directory is returned as the payload root.
pub fn extract_zip_to_staging(
    zip_path: &Path,
    staging_dir: &Path,
    exe_name: &str,
) -> Result<PathBuf, String> {
    if staging_dir.exists() {
        fs::remove_dir_all(staging_dir)
            .map_err(|e| format!("Failed to clean stale staging dir {}: {e}", staging_dir.display()))?;
    }
    fs::create_dir_all(staging_dir)
        .map_err(|e| format!("Failed to create staging dir {}: {e}", staging_dir.display()))?;

    let file = File::open(zip_path)
        .map_err(|e| format!("Failed to open update archive {}: {e}", zip_path.display()))?;
    let mut archive = ZipArchive::new(file)
        .map_err(|e| format!("Invalid ZIP archive {}: {e}", zip_path.display()))?;

    for idx in 0..archive.len() {
        let mut entry = archive
            .by_index(idx)
            .map_err(|e| format!("Failed reading ZIP entry #{idx}: {e}"))?;
        let rel_path = entry
            .enclosed_name()
            .ok_or_else(|| format!("Unsafe path in ZIP entry: {}", entry.name()))?;
        let out_path = staging_dir.join(rel_path);

        if entry.is_dir() {
            fs::create_dir_all(&out_path)
                .map_err(|e| format!("Failed creating dir {}: {e}", out_path.display()))?;
        } else {
            if let Some(parent) = out_path.parent() {
                fs::create_dir_all(parent)
                    .map_err(|e| format!("Failed creating parent {}: {e}", parent.display()))?;
            }
            let mut outfile = File::create(&out_path)
                .map_err(|e| format!("Failed creating file {}: {e}", out_path.display()))?;
            io::copy(&mut entry, &mut outfile)
                .map_err(|e| format!("Failed extracting {}: {e}", out_path.display()))?;
        }
    }

    Ok(resolve_payload_root(staging_dir, exe_name))
}

fn resolve_payload_root(staging_dir: &Path, exe_name: &str) -> PathBuf {
    if staging_dir.join(exe_name).is_file() {
        return staging_dir.to_path_buf();
    }

    if let Ok(mut entries) = fs::read_dir(staging_dir) {
        if let Some(Ok(first)) = entries.next() {
            if entries.next().is_none() && first.path().is_dir() && first.path().join(exe_name).is_file() {
                return first.path();
            }
        }
    }

    staging_dir.to_path_buf()
}

pub fn validate_staged_payload(payload_root: &Path, exe_name: &str) -> Result<(), String> {
    let required_files = [exe_name, "flutter_windows.dll"];
    for rel in required_files {
        let path = payload_root.join(rel);
        let meta = fs::metadata(&path).map_err(|_| {
            format!(
                "Update package is incomplete: missing required file '{}'",
                rel
            )
        })?;
        if !meta.is_file() || meta.len() == 0 {
            return Err(format!(
                "Update package is invalid: '{}' is empty or not a regular file",
                rel
            ));
        }
    }
    Ok(())
}

fn move_entry_with_retry(src: &Path, dst: &Path) -> io::Result<()> {
    let mut last_err = None;
    for attempt in 0..6 {
        match fs::rename(src, dst) {
            Ok(()) => return Ok(()),
            Err(err) => {
                last_err = Some(err);
                if attempt < 5 {
                    thread::sleep(Duration::from_millis(250));
                }
            }
        }
    }
    Err(last_err.unwrap_or_else(|| io::Error::other("rename failed")))
}

fn restore_from_backup(backup_dir: &Path, app_dir: &Path, moved_new_names: &[std::ffi::OsString]) -> Result<(), String> {
    let mut errors = Vec::new();

    for name in moved_new_names {
        let target = app_dir.join(name);
        if target.is_dir() {
            if let Err(e) = fs::remove_dir_all(&target) {
                errors.push(format!("remove new dir {}: {e}", target.display()));
            }
        } else if target.exists() {
            if let Err(e) = fs::remove_file(&target) {
                errors.push(format!("remove new file {}: {e}", target.display()));
            }
        }
    }

    if let Ok(entries) = fs::read_dir(backup_dir) {
        for entry in entries.flatten() {
            let src = entry.path();
            let dst = app_dir.join(entry.file_name());
            if let Err(e) = move_entry_with_retry(&src, &dst) {
                errors.push(format!("restore {} -> {}: {e}", src.display(), dst.display()));
            }
        }
    }

    if errors.is_empty() {
        let _ = fs::remove_dir_all(backup_dir);
        Ok(())
    } else {
        Err(errors.join("; "))
    }
}

pub fn atomic_swap_with_rollback(
    app_dir: &Path,
    payload_root: &Path,
    staging_dir: &Path,
    backup_dir: &Path,
) -> Result<(), String> {
    atomic_swap_internal(app_dir, payload_root, staging_dir, backup_dir, |_| Ok(()))
}

fn atomic_swap_internal<F>(
    app_dir: &Path,
    payload_root: &Path,
    staging_dir: &Path,
    backup_dir: &Path,
    mut before_move_hook: F,
) -> Result<(), String>
where
    F: FnMut(&std::ffi::OsStr) -> Result<(), String>,
{
    if backup_dir.exists() {
        fs::remove_dir_all(backup_dir)
            .map_err(|e| format!("Failed to clean stale backup dir {}: {e}", backup_dir.display()))?;
    }
    fs::create_dir_all(backup_dir)
        .map_err(|e| format!("Failed to create backup dir {}: {e}", backup_dir.display()))?;

    // Phase 1: Move existing application entries to .update_backup
    let existing_entries = fs::read_dir(app_dir)
        .map_err(|e| format!("Failed listing {}: {e}", app_dir.display()))?
        .filter_map(Result::ok)
        .filter(|entry| {
            let name = entry.file_name();
            name != STAGING_DIR_NAME && name != BACKUP_DIR_NAME
        })
        .collect::<Vec<_>>();

    for entry in existing_entries {
        let src = entry.path();
        let dst = backup_dir.join(entry.file_name());
        if let Err(e) = move_entry_with_retry(&src, &dst) {
            let rollback_res = restore_from_backup(backup_dir, app_dir, &[]);
            let _ = fs::remove_dir_all(staging_dir);
            return Err(match rollback_res {
                Ok(()) => format!(
                    "Failed backing up '{}': {e}. Previous version was restored.",
                    src.display()
                ),
                Err(rb_err) => format!(
                    "Failed backing up '{}': {e}. Rollback also encountered errors: {rb_err}",
                    src.display()
                ),
            });
        }
    }

    // Phase 2: Move staged entries into app_dir
    let staged_entries = fs::read_dir(payload_root)
        .map_err(|e| format!("Failed listing payload {}: {e}", payload_root.display()))?
        .filter_map(Result::ok)
        .collect::<Vec<_>>();

    let mut moved_new_names = Vec::with_capacity(staged_entries.len());
    for entry in staged_entries {
        let name = entry.file_name();
        let src = entry.path();
        let dst = app_dir.join(&name);

        let step_result = before_move_hook(&name).and_then(|()| {
            move_entry_with_retry(&src, &dst)
                .map_err(|e| format!("Failed installing '{}': {e}", dst.display()))
        });

        if let Err(err_msg) = step_result {
            let rollback_res = restore_from_backup(backup_dir, app_dir, &moved_new_names);
            let _ = fs::remove_dir_all(staging_dir);
            return Err(match rollback_res {
                Ok(()) => format!("{err_msg}. Previous version was safely restored."),
                Err(rb_err) => format!("{err_msg}. Rollback also encountered errors: {rb_err}"),
            });
        }
        moved_new_names.push(name);
    }

    // Phase 3: Cleanup staging and backup directories
    let _ = fs::remove_dir_all(staging_dir);
    let _ = fs::remove_dir_all(backup_dir);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use std::time::{SystemTime, UNIX_EPOCH};
    use zip::write::SimpleFileOptions;
    use zip::ZipWriter;

    fn temp_workspace(label: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("fladder_updater_test_{label}_{nanos}"));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn create_test_zip(zip_path: &Path, entries: &[(&str, &[u8])]) {
        let file = File::create(zip_path).unwrap();
        let mut writer = ZipWriter::new(file);
        let options = SimpleFileOptions::default();
        for (name, data) in entries {
            writer.start_file(*name, options).unwrap();
            writer.write_all(data).unwrap();
        }
        writer.finish().unwrap();
    }

    #[test]
    fn test_parse_args_valid_and_invalid() {
        let args = vec![
            "--app-dir".into(),
            r"C:\Users\Test\AppData\Local\Fladder".into(),
            "--zip".into(),
            r"C:\Temp\package.zip".into(),
            "--pid".into(),
            "4242".into(),
            "--timeout-secs".into(),
            "20".into(),
            "--no-launch".into(),
        ];
        let cfg = parse_args(&args).unwrap();
        assert_eq!(cfg.pid, 4242);
        assert_eq!(cfg.timeout_secs, 20);
        assert_eq!(cfg.exe_name, "fladder.exe");
        assert!(!cfg.launch_after);

        let missing_zip = vec!["--app-dir".into(), r"C:\Fladder".into()];
        assert!(parse_args(&missing_zip).is_err());

        let bad_pid = vec![
            "--app-dir".into(),
            "a".into(),
            "--zip".into(),
            "b".into(),
            "--pid".into(),
            "notanumber".into(),
        ];
        assert!(parse_args(&bad_pid).is_err());
    }

    #[test]
    fn test_extract_and_swap_success_replaces_files_including_updater() {
        let root = temp_workspace("swap_ok");
        let app_dir = root.join("app");
        fs::create_dir_all(app_dir.join("data")).unwrap();
        fs::write(app_dir.join("fladder.exe"), b"old-exe").unwrap();
        fs::write(app_dir.join("flutter_windows.dll"), b"old-dll").unwrap();
        fs::write(app_dir.join("updater.exe"), b"old-updater").unwrap();
        fs::write(app_dir.join("data/app.so"), b"old-so").unwrap();
        fs::write(app_dir.join("obsolete.dll"), b"should-be-removed").unwrap();

        let zip_path = root.join("package.zip");
        create_test_zip(
            &zip_path,
            &[
                ("fladder.exe", b"new-exe"),
                ("flutter_windows.dll", b"new-dll"),
                ("updater.exe", b"new-updater"),
                ("data/app.so", b"new-so"),
            ],
        );

        let staging = app_dir.join(STAGING_DIR_NAME);
        let backup = app_dir.join(BACKUP_DIR_NAME);
        let payload_root = extract_zip_to_staging(&zip_path, &staging, "fladder.exe").unwrap();
        validate_staged_payload(&payload_root, "fladder.exe").unwrap();
        atomic_swap_with_rollback(&app_dir, &payload_root, &staging, &backup).unwrap();

        assert_eq!(fs::read(app_dir.join("fladder.exe")).unwrap(), b"new-exe");
        assert_eq!(fs::read(app_dir.join("updater.exe")).unwrap(), b"new-updater");
        assert_eq!(fs::read(app_dir.join("data/app.so")).unwrap(), b"new-so");
        assert!(!app_dir.join("obsolete.dll").exists());
        assert!(!staging.exists());
        assert!(!backup.exists());

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn test_extract_unwraps_single_nested_root_directory() {
        let root = temp_workspace("nested_root");
        let zip_path = root.join("nested.zip");
        create_test_zip(
            &zip_path,
            &[
                ("Fladder-0.12.1-arm64/fladder.exe", b"exe-bytes"),
                ("Fladder-0.12.1-arm64/flutter_windows.dll", b"dll-bytes"),
            ],
        );

        let staging = root.join("staging");
        let payload_root = extract_zip_to_staging(&zip_path, &staging, "fladder.exe").unwrap();
        assert_eq!(payload_root, staging.join("Fladder-0.12.1-arm64"));
        validate_staged_payload(&payload_root, "fladder.exe").unwrap();

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn test_validation_fails_when_core_files_missing() {
        let root = temp_workspace("missing_core");
        let zip_path = root.join("bad.zip");
        create_test_zip(&zip_path, &[("fladder.exe", b"exe-only")]);

        let staging = root.join("staging");
        let payload_root = extract_zip_to_staging(&zip_path, &staging, "fladder.exe").unwrap();
        let err = validate_staged_payload(&payload_root, "fladder.exe").unwrap_err();
        assert!(err.contains("flutter_windows.dll"));

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn test_rollback_restores_previous_files_when_swap_fails() {
        let root = temp_workspace("rollback");
        let app_dir = root.join("app");
        fs::create_dir_all(app_dir.join("data")).unwrap();
        fs::write(app_dir.join("fladder.exe"), b"old-exe").unwrap();
        fs::write(app_dir.join("flutter_windows.dll"), b"old-dll").unwrap();
        fs::write(app_dir.join("data/app.so"), b"old-so").unwrap();

        let zip_path = root.join("package.zip");
        create_test_zip(
            &zip_path,
            &[
                ("fladder.exe", b"new-exe"),
                ("flutter_windows.dll", b"new-dll"),
                ("data/app.so", b"new-so"),
            ],
        );

        let staging = app_dir.join(STAGING_DIR_NAME);
        let backup = app_dir.join(BACKUP_DIR_NAME);
        let payload_root = extract_zip_to_staging(&zip_path, &staging, "fladder.exe").unwrap();
        validate_staged_payload(&payload_root, "fladder.exe").unwrap();

        let err = atomic_swap_internal(&app_dir, &payload_root, &staging, &backup, |name| {
            if name == "flutter_windows.dll" {
                Err("Simulated AV file lock".into())
            } else {
                Ok(())
            }
        })
        .unwrap_err();

        assert!(err.contains("restored"));
        assert_eq!(fs::read(app_dir.join("fladder.exe")).unwrap(), b"old-exe");
        assert_eq!(
            fs::read(app_dir.join("flutter_windows.dll")).unwrap(),
            b"old-dll"
        );
        assert_eq!(fs::read(app_dir.join("data/app.so")).unwrap(), b"old-so");
        assert!(!staging.exists());
        assert!(!backup.exists());

        let _ = fs::remove_dir_all(&root);
    }
}
