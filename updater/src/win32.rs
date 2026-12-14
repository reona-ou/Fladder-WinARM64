use std::time::Duration;

#[cfg(windows)]
mod imp {
    use std::ffi::c_void;
    use std::iter::once;
    use std::time::Duration;

    type Handle = *mut c_void;
    const SYNCHRONIZE: u32 = 0x0010_0000;
    const WAIT_OBJECT_0: u32 = 0x0000_0000;
    const WAIT_TIMEOUT: u32 = 0x0000_0102;
    const ERROR_INVALID_PARAMETER: u32 = 87;
    const MB_OK: u32 = 0x0000_0000;
    const MB_ICONERROR: u32 = 0x0000_0010;
    const MB_SETFOREGROUND: u32 = 0x0001_0000;

    #[link(name = "kernel32")]
    extern "system" {
        fn OpenProcess(dw_desired_access: u32, b_inherit_handle: i32, dw_process_id: u32) -> Handle;
        fn WaitForSingleObject(h_handle: Handle, dw_milliseconds: u32) -> u32;
        fn CloseHandle(h_object: Handle) -> i32;
        fn GetLastError() -> u32;
    }

    #[link(name = "user32")]
    extern "system" {
        fn MessageBoxW(
            h_wnd: Handle,
            lp_text: *const u16,
            lp_caption: *const u16,
            u_type: u32,
        ) -> i32;
    }

    pub fn wait_for_pid_exit(pid: u32, timeout: Duration) -> Result<(), String> {
        if pid == 0 {
            return Ok(());
        }

        // SAFETY: OpenProcess / WaitForSingleObject / CloseHandle are standard Win32 calls with valid handle lifecycle.
        unsafe {
            let handle = OpenProcess(SYNCHRONIZE, 0, pid);
            if handle.is_null() {
                let err = GetLastError();
                if err == ERROR_INVALID_PARAMETER {
                    // Process already exited.
                    return Ok(());
                }
                return Err(format!("OpenProcess(pid={pid}) failed with Win32 error {err}"));
            }

            let timeout_ms = timeout.as_millis().min(u32::MAX as u128) as u32;
            let wait_res = WaitForSingleObject(handle, timeout_ms);
            CloseHandle(handle);

            match wait_res {
                WAIT_OBJECT_0 => Ok(()),
                WAIT_TIMEOUT => Err(format!(
                    "Timed out after {}s waiting for Fladder (PID {pid}) to exit.",
                    timeout.as_secs()
                )),
                other => Err(format!(
                    "WaitForSingleObject(pid={pid}) returned unexpected code 0x{other:08X}"
                )),
            }
        }
    }

    pub fn show_error_dialog(title: &str, message: &str) {
        let title_w: Vec<u16> = title.encode_utf16().chain(once(0)).collect();
        let msg_w: Vec<u16> = message.encode_utf16().chain(once(0)).collect();
        // SAFETY: Null-terminated UTF-16 pointers live across the synchronous MessageBoxW call.
        unsafe {
            MessageBoxW(
                std::ptr::null_mut(),
                msg_w.as_ptr(),
                title_w.as_ptr(),
                MB_OK | MB_ICONERROR | MB_SETFOREGROUND,
            );
        }
    }
}

#[cfg(not(windows))]
mod imp {
    use std::time::Duration;

    pub fn wait_for_pid_exit(_pid: u32, _timeout: Duration) -> Result<(), String> {
        Ok(())
    }

    pub fn show_error_dialog(title: &str, message: &str) {
        eprintln!("[{title}] {message}");
    }
}

pub fn wait_for_pid_exit(pid: u32, timeout: Duration) -> Result<(), String> {
    imp::wait_for_pid_exit(pid, timeout)
}

pub fn show_error_dialog(title: &str, message: &str) {
    imp::show_error_dialog(title, message);
}
