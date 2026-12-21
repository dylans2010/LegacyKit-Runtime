/*
 * LegacyKit FFI shim — injected into the vendored touchHLE crate by
 * Scripts/build-runtime.sh (copied to src/legacykit_ffi.rs and registered
 * via `mod legacykit_ffi;` in lib.rs).
 *
 * Exposes a minimal C ABI so the Swift LegacyRuntime target can launch a
 * guest .app bundle inside an SDL host process.
 */

use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_int};
use std::sync::Mutex;

static LOG_SINK: Mutex<Option<extern "C" fn(*const c_char)>> = Mutex::new(None);

/// Installs (or clears) the global log callback.
#[no_mangle]
pub extern "C" fn legacykit_set_log_callback(callback: Option<extern "C" fn(*const c_char)>) {
    if let Ok(mut guard) = LOG_SINK.lock() {
        *guard = callback;
    }
}

fn emit_log(line: &str) {
    if let Ok(guard) = LOG_SINK.lock() {
        if let Some(cb) = *guard {
            if let Ok(cstr) = CString::new(line) {
                cb(cstr.as_ptr());
            }
        }
    }
}

/// Returns a static version string for the FFI layer.
#[no_mangle]
pub extern "C" fn legacykit_runtime_version() -> *const c_char {
    b"legacykit-ffi-1\0".as_ptr() as *const c_char
}

/// SDL_main-compatible entry point. The compatibility host app calls this via
/// `SDL_UIKitRunApp(argc, argv, legacykit_SDL_main)`. The guest bundle path is
/// taken from the `LEGACYKIT_GUEST_PATH` environment variable (set by the host
/// before launching), falling back to `argv[1]` when present.
#[no_mangle]
pub extern "C" fn legacykit_SDL_main(
    argc: std::ffi::c_int,
    argv: *const *const std::ffi::c_char,
) -> std::ffi::c_int {
    let guest_path = std::env::var("LEGACYKIT_GUEST_PATH").ok().or_else(|| {
        if argc > 1 && !argv.is_null() {
            unsafe { (*argv.add(1)).as_ref() }
                .map(|p| unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned())
        } else {
            None
        }
    });

    match guest_path {
        Some(path) if !path.is_empty() => legacykit_run_guest(
            CString::new(path).unwrap_or_default().as_ptr(),
        ),
        _ => {
            emit_log("legacykit: LEGACYKIT_GUEST_PATH not set; nothing to run");
            1
        }
    }
}

/// Runs a guest .app bundle until it exits. Blocks the calling thread.
/// Must be called from a thread where the host UI run loop is active
/// (on iOS: inside SDL_UIKitRunApp).
#[no_mangle]
pub extern "C" fn legacykit_run_guest(bundle_path: *const c_char) -> c_int {
    if bundle_path.is_null() {
        return -1;
    }
    let path = unsafe { CStr::from_ptr(bundle_path) }
        .to_string_lossy()
        .into_owned();

    crate::install_panic_hook();
    emit_log(&format!("legacykit: launching guest at {path}"));

    // Mirror what SDL_main does, but with an explicit bundle path.
    match crate::main([String::new(), path].into_iter()) {
        Ok(()) => {
            emit_log("legacykit: guest finished");
            0
        }
        Err(e) => {
            emit_log(&format!("legacykit: guest error: {e:?}"));
            1
        }
    }
}
