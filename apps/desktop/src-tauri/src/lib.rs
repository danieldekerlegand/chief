//! The native half of the observatory: the menu bar, notifications, links into the app, and chiefd's life.
//!
//! The page decides what to say, from the same model that draws the screens. This side only shows it,
//! so there is one reading of a snapshot and not two. Nothing here writes to a source or starts a loop.
use serde::Deserialize;
use std::{
    sync::Mutex,
    thread::{sleep, spawn},
    time::{Duration, Instant},
};
use tauri::{
    image::Image,
    menu::{CheckMenuItem, IsMenuItem, Menu, MenuItem, PredefinedMenuItem},
    tray::TrayIconBuilder,
    AppHandle, Emitter, Manager, WindowEvent, Wry,
};
use tauri_plugin_autostart::{MacosLauncher, ManagerExt as AutostartManagerExt};
use tauri_plugin_deep_link::DeepLinkExt;
use tauri_plugin_notification::{Action, ActionType, NotificationExt};
use tauri_plugin_opener::OpenerExt;
use tauri_plugin_shell::{process::CommandEvent, ShellExt};

/// The page asked for before the window could show one. The page takes it as soon as it listens.
#[derive(Default)]
struct Wanted(Mutex<Option<String>>);

#[derive(Default, Deserialize)]
struct Line {
    label: String,
    to: String,
}

#[derive(Default, Deserialize)]
struct Summary {
    status: String,
    waiting: usize,
    decisions: Vec<Line>,
    threats: Vec<Line>,
    loops: Vec<Line>,
    unread: Vec<Line>,
}

/// Bring the window forward, on a page if one is named.
fn show(app: &AppHandle, page: Option<&str>) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
    }
    if let Some(page) = page {
        *app.state::<Wanted>().0.lock().unwrap() = Some(page.into());
        let _ = app.emit("open", ());
    }
}

/// `chief://loop/orchard%2Fmain` is the page `#/loop/orchard%2Fmain`. Anything else opens nothing.
fn page_of(link: &str) -> Option<String> {
    let path = link.strip_prefix("chief://")?.trim_end_matches('/');
    let known = ["loops", "loop", "decisions", "decision", "sessions", "projects", "project", "market", "rivals", "finding", "shots", "history", "library", "sources"];
    let plain = path.len() < 500 && path.chars().all(|c| c.is_ascii_alphanumeric() || "/%-_.~:!*'()".contains(c));
    let whole = path.split('%').skip(1).all(|rest| rest.len() > 1 && rest.bytes().take(2).all(|b| b.is_ascii_hexdigit()));
    (plain && whole && known.contains(&path.split('/').next()?)).then(|| format!("#/{path}"))
}

/// The app's mark, drawn rather than shipped: a ring, with its centre filled while something waits.
fn mark(waiting: bool) -> Image<'static> {
    const SIZE: i32 = 44;
    let mut rgba = Vec::with_capacity((SIZE * SIZE * 4) as usize);
    for y in 0..SIZE {
        for x in 0..SIZE {
            let from = |v: i32| v as f32 - (SIZE - 1) as f32 / 2.0;
            let away = from(x).hypot(from(y));
            let edge = |radius: f32| (radius - away + 0.5).clamp(0.0, 1.0);
            let ring = edge(18.0) - edge(12.5);
            let ink = ring + if waiting { edge(8.0) } else { edge(3.5) };
            // macOS paints a template image itself; elsewhere the mark needs a colour that reads on any bar.
            let colour = if cfg!(target_os = "macos") { [0, 0, 0] } else if waiting { [240, 160, 32] } else { [74, 151, 239] };
            rgba.extend_from_slice(&[colour[0], colour[1], colour[2], (ink.min(1.0) * 255.0) as u8]);
        }
    }
    Image::new_owned(rgba, SIZE as u32, SIZE as u32)
}

fn build_menu(app: &AppHandle, summary: &Summary) -> tauri::Result<Menu<Wry>> {
    let word = |id: &str, text: &str, enabled: bool| MenuItem::with_id(app, id, text, enabled, None::<&str>);
    let mut lines: Vec<Box<dyn IsMenuItem<Wry>>> = vec![Box::new(word("status", &summary.status, false)?)];
    for (title, group) in [("Waiting on you", &summary.decisions), ("New threats", &summary.threats), ("Running", &summary.loops), ("Not read", &summary.unread)] {
        if group.is_empty() {
            continue;
        }
        lines.push(Box::new(PredefinedMenuItem::separator(app)?));
        lines.push(Box::new(word(title, title, false)?));
        for line in group {
            // A menu reads "&" as the mark of a shortcut.
            lines.push(Box::new(word(&line.to, &line.label.replace('&', "&&"), true)?));
        }
    }
    lines.push(Box::new(PredefinedMenuItem::separator(app)?));
    lines.push(Box::new(word("open", "Open Observatory", true)?));
    lines.push(Box::new(word("refresh", "Read sources now", true)?));
    let at_login = app.autolaunch().is_enabled().unwrap_or(false);
    lines.push(Box::new(CheckMenuItem::with_id(app, "autostart", "Open at login", true, at_login, None::<&str>)?));
    lines.push(Box::new(PredefinedMenuItem::separator(app)?));
    lines.push(Box::new(word("quit", "Quit Chief", true)?));
    Menu::with_items(app, &lines.iter().map(|line| line.as_ref()).collect::<Vec<_>>())
}

/// Run chiefd for as long as the app runs. It reads our end of its standard input and stops when that
/// closes, however the app ends. When chiefd itself ends, or another one holds its port, try again.
fn keep_chiefd(app: AppHandle) {
    spawn(move || {
        let mut wait = 1;
        loop {
            let started = Instant::now();
            if let Ok((mut events, _child)) = app.shell().sidecar("chiefd").and_then(|chiefd| chiefd.args(["--attached"]).spawn()) {
                while events.blocking_recv().is_some_and(|event| !matches!(event, CommandEvent::Terminated(_))) {}
            }
            wait = if started.elapsed() > Duration::from_secs(60) { 1 } else { (wait * 2).min(30) };
            sleep(Duration::from_secs(wait));
        }
    });
}

#[tauri::command]
fn wanted(app: AppHandle) -> Option<String> {
    app.state::<Wanted>().0.lock().unwrap().take()
}

#[tauri::command]
fn set_menu(app: AppHandle, menu: Summary) -> Result<(), String> {
    let Some(tray) = app.tray_by_id("chief") else { return Ok(()) };
    let update = || -> tauri::Result<()> {
        tray.set_menu(Some(build_menu(&app, &menu)?))?;
        tray.set_icon(Some(mark(menu.waiting > 0)))?;
        tray.set_icon_as_template(cfg!(target_os = "macos"))?;
        // Beside the mark on macOS, so the count is there without opening anything.
        tray.set_title((menu.waiting > 0).then(|| menu.waiting.to_string()))?;
        tray.set_tooltip(Some(&menu.status))
    };
    update().map_err(|error| error.to_string())
}

#[tauri::command]
async fn notify(app: AppHandle, title: String, body: String, to: Option<String>) -> Result<(), String> {
    // The plugin does not say when nothing is there to show it, as can be at login.
    #[cfg(target_os = "linux")]
    tauri::async_runtime::spawn_blocking(notify_rust::get_server_information).await.map_err(|error| error.to_string())?.map_err(|error| error.to_string())?;
    let note = app.notification().builder().title(title).body(body).extra("to", to);
    // macOS reports a click only on a notification that has a button.
    let note = if cfg!(target_os = "macos") { note.action_type_id("page") } else { note };
    note.show().map_err(|error| error.to_string())
}

#[tauri::command]
fn open_link(app: AppHandle, url: String) -> Result<(), String> {
    if !url.starts_with("https://") && !url.starts_with("http://") {
        return Err("only a web address can be opened".into());
    }
    app.opener().open_url(url, None::<&str>).map_err(|error| error.to_string())
}

fn chosen(app: &AppHandle, id: &str) {
    match id {
        "open" => show(app, None),
        "refresh" => {
            let _ = app.emit("refresh", ());
        }
        "autostart" => {
            let login = app.autolaunch();
            let _ = if login.is_enabled().unwrap_or(false) { login.disable() } else { login.enable() };
        }
        "quit" => app.exit(0),
        page if page.starts_with("#/") => show(app, Some(page)),
        _ => {}
    }
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        // First, so that a second start hands its link to the running app and never starts a second chiefd.
        .plugin(tauri_plugin_single_instance::init(|app, args, _| {
            show(app, args.iter().find_map(|arg| page_of(arg)).as_deref());
        }))
        .plugin(tauri_plugin_deep_link::init())
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_shell::init())
        .plugin(tauri_plugin_autostart::init(MacosLauncher::LaunchAgent, Some(vec!["--hidden"])))
        .invoke_handler(tauri::generate_handler![wanted, set_menu, notify, open_link])
        .setup(|app| {
            let handle = app.handle().clone();
            app.manage(Wanted::default());
            keep_chiefd(handle.clone());
            // A click on a notification opens the page it is about.
            let clicked = handle.clone();
            app.notification().register_action_types(vec![ActionType::builder("page").actions(vec![Action::builder("open", "Open").build()]).build()])?;
            app.notification().on_action(move |action| {
                let to = action.notification().and_then(|note| note.extra().get("to")).and_then(|to| to.as_str());
                show(&clicked, to.filter(|page| page.starts_with("#/")));
            })?;
            let first = Summary { status: "Reading your workspace…".into(), ..Default::default() };
            TrayIconBuilder::with_id("chief")
                .icon(mark(false))
                .icon_as_template(cfg!(target_os = "macos"))
                .tooltip("Chief Observatory")
                .menu(&build_menu(&handle, &first)?)
                .show_menu_on_left_click(true)
                .on_menu_event(|app, event| chosen(app, event.id().as_ref()))
                .build(app)?;
            app.deep_link().on_open_url(move |event| {
                show(&handle, event.urls().iter().find_map(|url| page_of(url.as_str())).as_deref());
            });
            // The link that started the app came before anything could listen for it.
            let first = std::env::args().find_map(|argument| page_of(&argument));
            if first.is_some() || !std::env::args().any(|argument| argument == "--hidden") {
                show(app.handle(), first.as_deref());
            }
            Ok(())
        })
        .on_window_event(|window, event| {
            if let WindowEvent::CloseRequested { api, .. } = event {
                api.prevent_close();
                let _ = window.hide();
            }
        })
        .build(tauri::generate_context!())
        .expect("error while starting Chief Observatory")
        .run(|_app, _event| {
            #[cfg(target_os = "macos")]
            if let tauri::RunEvent::Reopen { .. } = _event {
                show(_app, None);
            }
        });
}

#[cfg(test)]
mod tests {
    use super::page_of;

    #[test]
    fn a_link_opens_a_page_of_the_app_and_nothing_else() {
        assert_eq!(page_of("chief://loop/orchard%2Fmain").as_deref(), Some("#/loop/orchard%2Fmain"));
        assert_eq!(page_of("chief://loop/a%20(b)!").as_deref(), Some("#/loop/a%20(b)!"));
        assert_eq!(page_of("chief://finding/hold-a-slot").as_deref(), Some("#/finding/hold-a-slot"));
        assert_eq!(page_of("chief://decisions/").as_deref(), Some("#/decisions"));
        for refused in ["https://example.org/loop/a", "chief://", "chief://settings", "chief://loop/<script>", "chief://loop/a b", "chief://loop/%", "chief://loop/%2", "chief://loop/%zz", "--hidden"] {
            assert_eq!(page_of(refused), None, "{refused}");
        }
    }
}
