#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

//! WebKitGTK workarounds for GPUs that cannot do hardware acceleration
//! (e.g. Intel GMA 4500MHD in the Dell Latitude E4300). Without these the
//! window opens white and/or renders corrupted frames (garbled glyphs,
//! torn bands). Must run before GTK/WebKit initialise.
//! See: https://v2.tauri.app/develop/debug/linux-graphics/
#[cfg(target_os = "linux")]
fn linux_webkit_workarounds() {
    const DEFAULTS: [(&str, &str); 3] = [
        ("WEBKIT_DISABLE_DMABUF_RENDERER", "1"),
        ("WEBKIT_DISABLE_COMPOSITING_MODE", "1"),
        ("LIBGL_ALWAYS_SOFTWARE", "1"),
    ];
    for (key, value) in DEFAULTS {
        if std::env::var_os(key).is_none() {
            // SAFETY: called at the very start of main(), single-threaded.
            unsafe { std::env::set_var(key, value) };
        }
    }
}

fn main() {
    #[cfg(target_os = "linux")]
    linux_webkit_workarounds();

    app_lib::run()
}
