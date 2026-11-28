#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

#[cfg(target_os = "linux")]
fn linux_webkit_workarounds() {
    const DEFAULTS: [(&str, &str); 3] = [
        ("WEBKIT_DISABLE_DMABUF_RENDERER", "1"),
        ("WEBKIT_DISABLE_COMPOSITING_MODE", "1"),
        ("LIBGL_ALWAYS_SOFTWARE", "1"),
    ];
    for (key, value) in DEFAULTS {
        if std::env::var_os(key).is_none() {
            unsafe { std::env::set_var(key, value) };
        }
    }
}

fn main() {
    #[cfg(target_os = "linux")]
    linux_webkit_workarounds();
    app_lib::run()
}
