use super::*;
use base64::{Engine, engine::general_purpose::STANDARD};
use std::{fs, mem::size_of, path::PathBuf, ptr::null};
use tao::{
    dpi::{LogicalSize, PhysicalPosition, PhysicalSize},
    event::{Event, WindowEvent},
    event_loop::{ControlFlow, EventLoopBuilder},
    platform::windows::{WindowBuilderExtWindows, WindowExtWindows},
    window::{ResizeDirection, Window, WindowBuilder},
};
use tray_icon::{Icon, MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use window_size::{View, WindowSizes};
use windows_sys::Win32::{
    Foundation::*,
    Graphics::{Dwm::*, Gdi::*},
    NetworkManagement::IpHelper::*,
    System::{Diagnostics::ToolHelp::*, Power::*, Threading::*},
    UI::{Input::KeyboardAndMouse::*, WindowsAndMessaging::*},
};
use winreg::{RegKey, enums::*};
use wry::{
    MemoryUsageLevel, WebContext, WebViewBuilder, WebViewBuilderExtWindows, WebViewExtWindows,
};
fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(Some(0)).collect()
}
fn string(v: &[u16]) -> String {
    String::from_utf16_lossy(&v[..v.iter().position(|&x| x == 0).unwrap_or(v.len())]).to_lowercase()
}
pub(crate) fn adapter_index() -> Option<u32> {
    let mut index = 0;
    // SAFETY: GetBestInterface only writes the index through a valid pointer.
    let status = unsafe { GetBestInterface(u32::from_ne_bytes([1, 1, 1, 1]), &mut index) };
    (status == 0 && index != 0).then_some(index)
}
fn adapter() -> Option<(u32, String)> {
    let index = adapter_index()?;
    unsafe {
        let mut row = MIB_IF_ROW2 {
            InterfaceIndex: index,
            ..Default::default()
        };
        if GetIfEntry2(&mut row) != 0 {
            return None;
        }
        Some((
            index,
            format!("{} {}", string(&row.Alias), string(&row.Description)),
        ))
    }
}
pub(crate) fn happ_tunnel() -> bool {
    adapter().is_some_and(|(_, name)| clients::is_happ_adapter(&name))
}

fn proxy_owner() -> Option<u32> {
    let settings = RegKey::predef(HKEY_CURRENT_USER)
        .open_subkey(r"Software\Microsoft\Windows\CurrentVersion\Internet Settings")
        .ok()?;
    if settings.get_value::<u32, _>("ProxyEnable").ok()? == 0 {
        return None;
    }
    let server = settings.get_value::<String, _>("ProxyServer").ok()?;
    let port = clients::proxy_port(&server)?;
    // Read only the local listener owning the configured loopback proxy.
    let mut size = 0;
    let ipv6 = server.contains("[::1]");
    let family = if ipv6 { 23 } else { 2 };
    unsafe {
        GetExtendedTcpTable(
            std::ptr::null_mut(),
            &mut size,
            0,
            family,
            TCP_TABLE_OWNER_PID_LISTENER,
            0,
        );
        if !(4..=16_777_216).contains(&size) {
            return Some(0);
        }
        let mut buffer = vec![0u32; (size as usize).div_ceil(4)];
        if GetExtendedTcpTable(
            buffer.as_mut_ptr().cast(),
            &mut size,
            0,
            family,
            TCP_TABLE_OWNER_PID_LISTENER,
            0,
        ) != 0
        {
            return Some(0);
        }
        let stride = if ipv6 {
            size_of::<MIB_TCP6ROW_OWNER_PID>()
        } else {
            size_of::<MIB_TCPROW_OWNER_PID>()
        } / 4;
        for row in buffer[1..].chunks_exact(stride).take(buffer[0] as usize) {
            if ipv6 {
                let entry = &*row.as_ptr().cast::<MIB_TCP6ROW_OWNER_PID>();
                if u16::from_be(entry.dwLocalPort as u16) == port
                    && (entry.ucLocalAddr == [0; 16]
                        || entry.ucLocalAddr == std::net::Ipv6Addr::LOCALHOST.octets())
                {
                    return Some(entry.dwOwningPid);
                }
            } else {
                let entry = &*row.as_ptr().cast::<MIB_TCPROW_OWNER_PID>();
                if u16::from_be(entry.dwLocalPort as u16) == port
                    && (entry.dwLocalAddr == 0 || entry.dwLocalAddr.to_ne_bytes()[0] == 127)
                {
                    return Some(entry.dwOwningPid);
                }
            }
        }
    }
    Some(0)
}
pub fn detect() -> (String, bool) {
    let mut processes = clients::Processes::new();
    unsafe {
        let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if snap != INVALID_HANDLE_VALUE {
            let mut e = PROCESSENTRY32W {
                dwSize: size_of::<PROCESSENTRY32W>() as u32,
                ..Default::default()
            };
            let mut ok = Process32FirstW(snap, &mut e);
            while ok != 0 {
                processes.insert(
                    e.th32ProcessID,
                    (e.th32ParentProcessID, string(&e.szExeFile)),
                );
                ok = Process32NextW(snap, &mut e);
            }
            CloseHandle(snap);
        }
    }
    clients::classify(
        adapter().as_ref().map(|(_, s)| s.as_str()),
        &processes,
        proxy_owner(),
    )
}
// Keep preview settings, WebView storage and login entries separate from stable builds.
const APP_NAME: &str = if env!("CARGO_PKG_VERSION_PRE").is_empty() {
    "VPN Meter"
} else if env!("CARGO_PKG_VERSION_PRE").as_bytes()[0] == b'r' {
    "VPN Meter RC"
} else {
    "VPN Meter Test"
};
fn login(enable: Option<bool>) -> bool {
    let Ok((key, _)) = RegKey::predef(HKEY_CURRENT_USER)
        .create_subkey(r"Software\Microsoft\Windows\CurrentVersion\Run")
    else {
        return false;
    };
    let value = format!(
        "\"{}\" --background",
        std::env::current_exe().unwrap().display()
    );
    match enable {
        Some(true) => {
            let _ = key.set_value(APP_NAME, &value);
        }
        Some(false) => {
            let _ = key.delete_value(APP_NAME);
        }
        None => {}
    }
    key.get_value::<String, _>(APP_NAME)
        .is_ok_and(|x| x == value)
}
fn work_area(window: &Window) -> (RECT, f64) {
    unsafe {
        let mut p = POINT::default();
        GetCursorPos(&mut p);
        let h = MonitorFromPoint(p, MONITOR_DEFAULTTONEAREST);
        let mut info = MONITORINFO {
            cbSize: size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        GetMonitorInfoW(h, &mut info);
        let scale = window
            .available_monitors()
            .find(|monitor| {
                let origin = monitor.position();
                let size = monitor.size();
                (0..size.width as i64).contains(&(i64::from(p.x) - i64::from(origin.x)))
                    && (0..size.height as i64).contains(&(i64::from(p.y) - i64::from(origin.y)))
            })
            .map_or_else(|| window.scale_factor(), |monitor| monitor.scale_factor());
        (info.rcWork, scale)
    }
}
fn apply_corners(window: &Window, compact: bool) {
    let preference = if compact {
        DWMWCP_ROUNDSMALL
    } else {
        DWMWCP_ROUND
    };
    unsafe {
        // The entire panel fills the client area. DWM draws its single outer contour.
        DwmSetWindowAttribute(
            window.hwnd() as HWND,
            DWMWA_WINDOW_CORNER_PREFERENCE as u32,
            (&preference as *const i32).cast(),
            size_of::<i32>() as u32,
        );
    }
}
struct WindowLayout {
    path: PathBuf,
    sizes: WindowSizes,
    view: View,
    applied: LogicalSize<u32>,
    resize_due: Option<Instant>,
}

impl WindowLayout {
    fn new(path: PathBuf) -> Self {
        Self {
            sizes: fs::read(&path)
                .ok()
                .and_then(|data| serde_json::from_slice(&data).ok())
                .unwrap_or_default(),
            path,
            view: View::Panel,
            applied: LogicalSize::new(434, 696),
            resize_due: None,
        }
    }

    fn remember(&mut self, window: &Window) -> bool {
        self.resize_due = None;
        if !window.is_visible()
            || self.view == View::Speed
            || window.is_minimized()
            || window.is_maximized()
        {
            return false;
        }
        let size = window.inner_size().to_logical::<u32>(window.scale_factor());
        if self.applied.width.abs_diff(size.width) <= 1
            && self.applied.height.abs_diff(size.height) <= 1
        {
            return false;
        }
        self.applied = size;
        if !self.sizes.remember(self.view, [size.width, size.height]) {
            return false;
        }
        if let Ok(value) = serde_json::to_value(&self.sizes) {
            save(&self.path, &value);
        }
        true
    }

    fn show(&mut self, window: &Window, kind: &str) {
        self.remember(window);
        let view = match kind {
            "hide" => {
                window.set_visible(false);
                return;
            }
            "widget" => View::Widget,
            "speed" => View::Speed,
            _ => View::Panel,
        };
        if window.is_visible() && self.view == view {
            if view != View::Speed {
                window.set_focus();
            }
            return;
        }
        self.view = view;
        let (work, scale) = work_area(window);
        let usable = [
            ((work.right - work.left - 20).max(1) as f64 / scale) as u32,
            ((work.bottom - work.top - 20).max(1) as f64 / scale) as u32,
        ];
        let [w, h] = self.sizes.fit(view, usable);
        let [min_w, min_h] = view.minimum();
        // Apply pixel dimensions for the monitor under the pointer, including mixed DPI setups.
        let min = LogicalSize::new(min_w.min(usable[0]), min_h.min(usable[1]));
        let size: PhysicalSize<u32> = LogicalSize::new(w, h).to_physical(scale);
        window.set_resizable(view != View::Speed);
        apply_corners(window, view == View::Speed);
        window.set_min_inner_size(Some(min));
        let x = work.right - size.width as i32 - 10;
        let y = work.bottom - size.height as i32 - 10;
        window.set_outer_position(PhysicalPosition::new(x.max(work.left), y.max(work.top)));
        window.set_inner_size(size);
        self.applied = LogicalSize::new(w, h);
        window.set_visible(true);
        if view != View::Speed {
            window.set_focus();
        }
    }
}

// Keep IPC and scheduling alive while letting WebView2 trim hidden content.
fn webview_visibility(view: &wry::WebView, visible: bool) {
    let _ = view.set_visible(visible);
    let _ = view.set_memory_usage_level(if visible {
        MemoryUsageLevel::Normal
    } else {
        MemoryUsageLevel::Low
    });
}

fn resize_direction(value: &Value) -> Option<ResizeDirection> {
    Some(match value.as_str()? {
        "n" => ResizeDirection::North,
        "s" => ResizeDirection::South,
        "e" => ResizeDirection::East,
        "w" => ResizeDirection::West,
        "ne" => ResizeDirection::NorthEast,
        "nw" => ResizeDirection::NorthWest,
        "se" => ResizeDirection::SouthEast,
        "sw" => ResizeDirection::SouthWest,
        _ => return None,
    })
}
fn html() -> String {
    let mut src = include_str!("../ui/index.html")
        .replace("/*STYLE*/", include_str!("../ui/style.css"))
        .replace("/*SCRIPT*/", include_str!("../ui/app.js"));
    for (key, data) in [
        ("BLANC", &include_bytes!("../../macos/Blanc.png")[..]),
        ("AMNEZIA", &include_bytes!("../../macos/Amnezia.png")[..]),
        ("HAPPICON", &include_bytes!("../../macos/Happ.png")[..]),
        ("WARPICON", &include_bytes!("../../macos/WARP.png")[..]),
    ] {
        src = src.replace(&format!("@{key}@"), &STANDARD.encode(data));
    }
    src
}
fn save(path: &PathBuf, value: &Value) {
    if let Some(parent) = path.parent()
        && let Ok(mut temp) = tempfile::NamedTempFile::new_in(parent)
        && serde_json::to_writer(&mut temp, value).is_ok()
    {
        let _ = temp.persist(path);
    }
}
fn failure(s: &str) {
    if std::env::args().any(|s| s == "--smoke-test") {
        std::process::exit(3)
    }
    unsafe {
        MessageBoxW(
            std::ptr::null_mut(),
            wide(s).as_ptr(),
            wide("VPN Meter").as_ptr(),
            MB_OK | MB_ICONERROR,
        );
    }
}
fn toast(message: &str) -> windows::core::Result<()> {
    use windows::{
        Data::Xml::Dom::XmlDocument,
        UI::Notifications::{ToastNotification, ToastNotificationManager},
        core::HSTRING,
    };
    let id = "VPNMeter.Desktop";
    if let Ok((key, _)) = RegKey::predef(HKEY_CURRENT_USER)
        .create_subkey(r"Software\Classes\AppUserModelId\VPNMeter.Desktop")
    {
        let _ = key.set_value("DisplayName", &"VPN Meter");
    }
    let safe = message
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;");
    let doc = XmlDocument::new()?;
    doc.LoadXml(&HSTRING::from(format!(r#"<toast><visual><binding template="ToastGeneric"><text>VPN Meter</text><text>{safe}</text></binding></visual></toast>"#)))?;
    ToastNotificationManager::CreateToastNotifierWithId(&HSTRING::from(id))?
        .Show(&ToastNotification::CreateToastNotification(&doc)?)
}
fn metered() -> bool {
    use windows::Networking::Connectivity::{NetworkCostType, NetworkInformation};
    NetworkInformation::GetInternetConnectionProfile()
        .and_then(|profile| profile.GetConnectionCost())
        .is_ok_and(|cost| {
            cost.Roaming().unwrap_or(false)
                || matches!(
                    cost.NetworkCostType(),
                    Ok(NetworkCostType::Fixed | NetworkCostType::Variable)
                )
        })
}
pub fn launch() {
    let smoke = std::env::args().any(|s| s == "--smoke-test");
    let lock = unsafe { CreateMutexW(null(), 0, wide("Local\\VPNMeter.Soniq.2").as_ptr()) };
    if !smoke && !lock.is_null() && unsafe { GetLastError() } == ERROR_ALREADY_EXISTS {
        return;
    }
    let dir = PathBuf::from(std::env::var_os("LOCALAPPDATA").unwrap_or_default()).join(APP_NAME);
    if fs::create_dir_all(&dir).is_err() {
        failure("Нет доступа к папке настроек");
        return;
    }
    let state = dir.join("state.json");
    let mut layout = WindowLayout::new(dir.join("windows.json"));
    #[cfg(feature = "diagnostics")]
    let mut journal = diagnostics::Journal::new(&dir);
    #[cfg(feature = "diagnostics")]
    if !smoke {
        let windows_build = RegKey::predef(HKEY_LOCAL_MACHINE)
            .open_subkey(r"SOFTWARE\Microsoft\Windows NT\CurrentVersion")
            .and_then(|key| key.get_value::<String, _>("CurrentBuildNumber"))
            .ok()
            .and_then(|build| build.parse::<u32>().ok());
        journal.record(
            "launch",
            json!({"version":update::VERSION,"windows_build":windows_build}),
        );
    }
    let events = EventLoopBuilder::<Value>::with_user_event().build();
    let proxy = events.create_proxy();
    let emit: Emit = Arc::new(move |v| {
        let _ = proxy.send_event(v);
    });
    let Ok(window) = WindowBuilder::new()
        .with_title(APP_NAME)
        .with_decorations(false)
        .with_resizable(true)
        .with_min_inner_size(LogicalSize::new(320, 320))
        .with_skip_taskbar(true)
        .with_always_on_top(true)
        .with_inner_size(LogicalSize::new(434., 696.))
        .with_visible(smoke)
        .build(&events)
    else {
        failure("Не удалось создать окно VPN Meter.");
        return;
    };
    apply_corners(&window, false);
    let Ok(icon) = Icon::from_resource(1, Some((32, 32))) else {
        failure("Не удалось загрузить значок VPN Meter.");
        return;
    };
    let Ok(tray) = TrayIconBuilder::new()
        .with_icon(icon)
        .with_tooltip(APP_NAME)
        .build()
    else {
        failure("Не удалось добавить VPN Meter в системный трей.");
        return;
    };
    let send = emit.clone();
    TrayIconEvent::set_event_handler(Some(move |ev| {
        if let TrayIconEvent::Click {
            button,
            button_state: MouseButtonState::Up,
            ..
        } = ev
        {
            let alt = unsafe { GetAsyncKeyState(VK_MENU as i32) } < 0;
            let shift = unsafe { GetAsyncKeyState(VK_SHIFT as i32) } < 0;
            send(
                json!({"click":if button==MouseButton::Right{"test"}else if alt{"history"}else if shift{"extended"}else{"panel"}}),
            )
        }
    }));
    let send = emit.clone();
    let mut context = WebContext::new(Some(dir.join("webview")));
    let view = match WebViewBuilder::new_with_web_context(&mut context)
        // Use a single local origin so startup never depends on NavigateToString's
        // transient data: URL or its document size limit. No HTTP listener is used.
        .with_custom_protocol("vpnmeter".into(), |_, req| {
            if req.uri().path() != "/index.html" {
                return wry::http::Response::builder()
                    .status(404)
                    .body(std::borrow::Cow::Borrowed(&[] as &[u8]))
                    .unwrap();
            }
            wry::http::Response::builder()
                .header("Content-Type", "text/html; charset=utf-8")
                .header("Cache-Control", "no-store")
                .body(std::borrow::Cow::Owned(html().into_bytes()))
                .unwrap()
        })
        .with_url("vpnmeter://localhost/index.html")
        .with_devtools(false)
        .with_default_context_menus(false)
        .with_navigation_handler(|url| {
            url == "http://vpnmeter.localhost/index.html"
                || url == "https://vpnmeter.localhost/index.html"
        })
        .with_new_window_req_handler(|_, _| wry::NewWindowResponse::Deny)
        .with_ipc_handler(move |req| {
            if req.uri().host() != Some("vpnmeter.localhost") {
                return;
            }
            if let Ok(v) = serde_json::from_str::<Value>(req.body()) {
                send(json!({"request":v}))
            }
        })
        .build(&window)
    {
        Ok(view) => view,
        Err(_) => {
            #[cfg(feature = "diagnostics")]
            if !smoke {
                journal.record("webview_start_failed", json!({}));
            }
            failure("Не удалось открыть интерфейс. Проверьте Microsoft Edge WebView2 Runtime.");
            return;
        }
    };
    if smoke {
        thread::spawn(|| {
            thread::sleep(Duration::from_secs(40));
            std::process::exit(4);
        });
    }
    let net = Network::default();
    let mut active: Option<Stop> = None;
    let mut interrupted = false;
    let mut started_at = std::time::SystemTime::now();
    let mut checking = false;
    let mut routing = false;
    let mut stale_route = false;
    let background = std::env::args().any(|s| s == "--background");
    let (send, t) = (emit.clone(), net.traffic.clone());
    thread::spawn(move || {
        let mut last = 0;
        let mut previous = std::time::SystemTime::now();
        loop {
            thread::sleep(Duration::from_secs(5));
            let now = std::time::SystemTime::now();
            let resumed = now
                .duration_since(previous)
                .is_ok_and(|dt| dt >= Duration::from_secs(20));
            previous = now;
            let mut power = SYSTEM_POWER_STATUS::default();
            unsafe {
                GetSystemPowerStatus(&mut power);
            }
            let adapter = adapter_index().unwrap_or(0);
            send(
                json!({"tick":true,"resumed":resumed,"metered":metered(),"battery":power.ACLineStatus==0,"pathChange":last!=0&&last!=adapter,"online":adapter!=0,"rx":t.0.swap(0,Ordering::Relaxed),"tx":t.1.swap(0,Ordering::Relaxed)}),
            );
            last = adapter;
        }
    });
    #[cfg(feature = "diagnostics")]
    let mut job_started = None::<(&'static str, Instant)>;
    #[cfg(feature = "diagnostics")]
    let mut last_conditions = None;
    events.run(move |event, _, flow| {
        if layout.resize_due.is_some_and(|deadline| deadline <= Instant::now()) {
            let _remembered = layout.remember(&window);
            #[cfg(feature = "diagnostics")]
            if _remembered && !smoke {
                let size = window.inner_size();
                journal.record("resize", json!({"view":if layout.view == View::Widget {"widget"} else {"panel"},
                    "width_px":size.width,"height_px":size.height,"scale":window.scale_factor()}));
            }
        }
        *flow = layout.resize_due.map_or(ControlFlow::Wait, ControlFlow::WaitUntil);
        let mut v = match event {
            Event::WindowEvent { event: WindowEvent::Resized(_), .. } if !smoke && layout.view != View::Speed => {
                let deadline = Instant::now() + Duration::from_millis(400);
                layout.resize_due = Some(deadline);
                *flow = ControlFlow::WaitUntil(deadline);
                return;
            }
            Event::WindowEvent { event: WindowEvent::ScaleFactorChanged { scale_factor, new_inner_size, .. }, .. } => {
                layout.applied = new_inner_size.to_logical(scale_factor);
                return;
            }
            Event::WindowEvent { event: WindowEvent::CloseRequested, .. } => {
                layout.show(&window, "hide");
                webview_visibility(&view,false);
                let _ = view.evaluate_script("window.receive({hidden:true})");
                return;
            }
            Event::UserEvent(data) => data,
            _ => return,
        };
        // A delayed timer after sleep must not reuse a stale route or
        // count time spent asleep as part of a throughput measurement.
        if v["tick"] == true {
            let resumed = v["resumed"] == true;
            if routing && (resumed || v["pathChange"] == true || v["online"] == false) {
                stale_route = true;
            }
            if resumed && let Some(flag) = &active
                && started_at.elapsed().is_ok_and(|dt| dt >= Duration::from_secs(15)) {
                interrupted = true;
                flag.store(true, Ordering::Relaxed);
            }
        }
        if v["finished"] == true && std::mem::take(&mut interrupted) {
            v = json!({"finished":true,"cancelled":true,"error":"Замер прерван после паузы системы"});
        }
        #[cfg(feature = "diagnostics")]
        if !smoke {
            if v.get("jobClient").is_some() {
                journal.record("measurement_client", json!({"client":diagnostics::provider(&v["jobClient"]),
                    "happ_tunnel":v["tunnel"]==true}));
                return;
            }
            if v.get("routeProbe").is_some() || v.get("blockProbe").is_some() {
                // These values are backend constants. The formatter allowlists reason codes.
                let phase = v["routeProbe"].as_str().or(v["blockProbe"].as_str());
                journal.record("measurement_probe", json!({"phase":phase,
                    "from_start_ms":job_started.map(|(_, started)| started.elapsed().as_millis()),
                    "dns_ms":v["timing"]["dns_ms"].as_u64(),"headers_ms":v["timing"]["headers_ms"].as_u64(),
                    "stage":v["timing"]["stage"].as_str().filter(|s| matches!(*s,"dns"|"response"|"connect_or_headers")),"result":diagnostics::outcome(&v["outcome"]),
                    "ms":v["ms"].as_u64(),"attempts":v["attempts"].as_u64(),
                    "server":v["server"].as_str().filter(|s| NAMES.contains(s))}));
                return;
            }
            if v["routeDifference"] == true {
                journal.record("route_changed", json!({"ip_changed":v["ip_changed"]==true,
                    "country_changed":v["country_changed"]==true,"client_changed":v["client_changed"]==true,
                    "warp_changed":v["warp_changed"]==true,"zapret_changed":v["zapret_changed"]==true}));
                return;
            }
            if let Some(route) = v.get("routeResult") {
                journal.record("route_check", json!({"ok":route.is_object(),
                    "client":diagnostics::provider(&route["client"]),"zapret":route["zapret"]==true,
                    "reason":diagnostics::outcome(&v["routeStatus"]),"ms":v["routeMs"].as_u64()}));
            }
            if v["finished"] == true && let Some((task, started)) = job_started.take() {
                journal.record("job_end", json!({"task":task,"ms":started.elapsed().as_millis(),
                    "result":diagnostics::result(&v)}));
            }
            if v["tick"] == true {
                let conditions = (v["online"]==true, v["metered"]==true, v["battery"]==true);
                if last_conditions != Some(conditions) || v["pathChange"]==true || v["resumed"]==true {
                    journal.record("network", json!({"online":conditions.0,"metered":conditions.1,
                        "battery":conditions.2,"adapter_changed":v["pathChange"]==true,"resumed":v["resumed"]==true}));
                    last_conditions = Some(conditions);
                }
            }
        }
        if v["finished"] == true { active = None; }
        if v.get("update").is_some() { checking = false; }
        if v.get("routeResult").is_some() {
            routing = false;
            // The foreground test owns the route even if it finished (or was
            // cancelled) before a pre-existing background request returned.
            if std::mem::take(&mut stale_route) { return; }
        }
        if let Some(r) = v.get("request") {
            let command = r["cmd"].as_str().unwrap_or("");
            match command {
                "ready" => {
                    let saved = fs::read(&state).ok()
                        .and_then(|x| serde_json::from_slice::<Value>(&x).ok()).unwrap_or(json!({}));
                    v = json!({"ready":true,"saved":saved,"version":update::VERSION,"login":login(None),
                        "background":background,"smoke":smoke,"diagnostics":cfg!(feature = "diagnostics")});
                    if !smoke {
                        if background { webview_visibility(&view,false); }
                        else { layout.show(&window, "panel"); }
                    }
                    #[cfg(feature = "diagnostics")]
                    if !smoke { journal.record("webview_ready", json!({"scale":window.scale_factor()})); }
                }
                "smoke" if smoke => std::process::exit(if r["ok"] == true { 0 } else { 2 }),
                "save" => { save(&state, &r["data"]); return; }
                "show" => {
                    let kind = match r["kind"].as_str() {
                        Some("speed") => "speed", Some("widget") => "widget",
                        Some("hide") => "hide", _ => "panel",
                    };
                    let visible = window.is_visible();
                    layout.show(&window, kind);
                    if visible != window.is_visible() { webview_visibility(&view, !visible); }
                    #[cfg(feature = "diagnostics")]
                    if !smoke {
                        let size = window.inner_size();
                        journal.record("window", json!({"view":kind,"width_px":size.width,
                            "height_px":size.height,"scale":window.scale_factor()}));
                    }
                    return;
                }
                #[cfg(feature = "diagnostics")]
                "diagnostics" if !smoke => {
                    if let Some(path) = rfd::FileDialog::new()
                        .set_file_name("VPN-Meter-Diagnostics.jsonl")
                        .add_filter("JSON Lines", &["jsonl"]).save_file()
                        && journal.export(&path).is_err()
                    {
                        failure("Не удалось сохранить диагностику");
                    }
                    return;
                }
                #[cfg(feature = "diagnostics")]
                "ui-error" if !smoke => {
                    journal.record("ui_error", json!({"promise":r["promise"]==true}));
                    return;
                }
                #[cfg(feature = "diagnostics")]
                "tab" if !smoke => {
                    if let Some(index) = r["index"].as_u64().filter(|&index| index < 4) {
                        journal.record("tab", json!({"index":index}));
                    }
                    return;
                }
                "drag" => { let _ = window.drag_window(); return; }
                "resize" if !smoke && layout.view != View::Speed && window.is_visible() => {
                    if let Some(direction) = resize_direction(&r["edge"]) {
                        let _ = window.drag_resize_window(direction);
                    }
                    return;
                }
                "exit" => {
                    if !smoke { layout.remember(&window); }
                    #[cfg(feature = "diagnostics")]
                    if !smoke { journal.record("exit", json!({})); }
                    *flow = ControlFlow::Exit;
                    return;
                }
                "login" => v = json!({"login":login(r["enable"].as_bool())}),
                "notify" => {
                    let body = r["body"].as_str().unwrap_or("").to_owned();
                    thread::spawn(move || { let _ = toast(&body); });
                    return;
                }
                "tip" => {
                    let _ = tray.set_tooltip(Some(r["value"].as_str().unwrap_or(APP_NAME)));
                    return;
                }
                "csv" => {
                    if let Some(path) = rfd::FileDialog::new().set_file_name("VPN Meter.csv")
                        .add_filter("CSV", &["csv"]).save_file()
                        && fs::write(path, r["text"].as_str().unwrap_or("")).is_err()
                    {
                        failure("Не удалось сохранить CSV");
                    }
                    return;
                }
                "route" if !routing && active.is_none() => {
                    routing = true;
                    let n = net.clone();
                    let cb = emit.clone();
                    thread::spawn(move || {
                        #[cfg(feature = "diagnostics")]
                        let started = Instant::now();
                        let route = n.route();
                        #[cfg(feature = "diagnostics")]
                        cb(json!({"routeResult":route.as_ref().ok(),
                            "routeStatus":route.as_ref().err().map_or("ok", |e| e.as_str()),
                            "routeMs":started.elapsed().as_millis()}));
                        #[cfg(not(feature = "diagnostics"))]
                        cb(json!({"routeResult":route.ok()}));
                    });
                    return;
                }
                "test" | "sites" | "stability" if active.is_none() => {
                    let stop = Arc::new(AtomicBool::new(false));
                    active = Some(stop.clone());
                    started_at = std::time::SystemTime::now();
                    if command == "test" && routing { stale_route = true; }
                    #[cfg(feature = "diagnostics")]
                    if !smoke {
                        let task = match command { "test" => "test", "sites" => "sites", _ => "stability" };
                        job_started = Some((task, Instant::now()));
                        let mode = r["mode"].as_str().filter(|k| ["Задержка","Быстрый","Полный","Расширенный"].contains(k));
                        let trigger = r["trigger"].as_str().filter(|k| ["Вручную","Смена сети","Расписание"].contains(k));
                        journal.record("job_start", json!({"task":task,"mode":mode,"trigger":trigger,
                            "vpn_only":r["vpnOnly"]==true,"fallback":r["fallback"]!=false}));
                    }
                    job(net.clone(), r.clone(), stop, emit.clone());
                    return;
                }
                "stop" => {
                    if let Some(flag) = &active { flag.store(true, Ordering::Relaxed); }
                    return;
                }
                "update" if !checking => {
                    checking = true;
                    let cb = emit.clone();
                    let install = r["install"] == true;
                    thread::spawn(move || cb(json!({"update":update::check(install).unwrap_or_else(|e| e.to_string())})));
                    return;
                }
                _ => return,
            }
        }
        if v["click"] == "panel" && window.is_visible() { v["visible"] = json!(true); }
        let _ = view.evaluate_script(&format!("window.receive({v})"));
    });
}
