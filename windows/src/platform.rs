use super::*;
use base64::{Engine, engine::general_purpose::STANDARD};
use std::{fs, mem::size_of, path::PathBuf, ptr::null};
use tao::{
    dpi::{LogicalSize, PhysicalPosition},
    event::{Event, WindowEvent},
    event_loop::{ControlFlow, EventLoopBuilder},
    platform::windows::WindowBuilderExtWindows,
    window::{Window, WindowBuilder},
};
use tray_icon::{Icon, MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use windows_sys::Win32::{
    Foundation::*,
    Graphics::Gdi::*,
    NetworkManagement::IpHelper::*,
    System::{Diagnostics::ToolHelp::*, Power::*, Threading::*},
    UI::{Input::KeyboardAndMouse::*, WindowsAndMessaging::*},
};
use winreg::{RegKey, enums::*};
use wry::{WebContext, WebViewBuilder, WebViewBuilderExtWindows};
fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(Some(0)).collect()
}
fn string(v: &[u16]) -> String {
    String::from_utf16_lossy(&v[..v.iter().position(|&x| x == 0).unwrap_or(v.len())]).to_lowercase()
}
fn adapter() -> Option<(u32, String)> {
    unsafe {
        let mut index = 0;
        if GetBestInterface(u32::from_ne_bytes([1, 1, 1, 1]), &mut index) != 0 {
            return None;
        }
        let mut row = MIB_IF_ROW2::default();
        row.InterfaceIndex = index;
        if GetIfEntry2(&mut row) != 0 {
            return None;
        }
        Some((
            index,
            format!("{} {}", string(&row.Alias), string(&row.Description)),
        ))
    }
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
            let mut e = PROCESSENTRY32W::default();
            e.dwSize = size_of::<PROCESSENTRY32W>() as u32;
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
            let _ = key.set_value("VPN Meter", &value);
        }
        Some(false) => {
            let _ = key.delete_value("VPN Meter");
        }
        None => {}
    }
    key.get_value::<String, _>("VPN Meter")
        .is_ok_and(|x| x == value)
}
fn work_area() -> RECT {
    unsafe {
        let mut p = POINT::default();
        GetCursorPos(&mut p);
        let h = MonitorFromPoint(p, MONITOR_DEFAULTTONEAREST);
        let mut info = MONITORINFO::default();
        info.cbSize = size_of::<MONITORINFO>() as u32;
        GetMonitorInfoW(h, &mut info);
        info.rcWork
    }
}
fn show(window: &Window, kind: &str) {
    if kind == "hide" {
        window.set_visible(false);
        return;
    }
    let (w, h): (f64, f64) = match kind {
        "speed" => (252., 68.),
        "widget" => (356., 368.),
        _ => (434., 696.),
    };
    let r = work_area();
    let scale = window.scale_factor();
    let h = h.min(f64::from(r.bottom - r.top - 28) / scale);
    window.set_inner_size(LogicalSize::new(w, h));
    let x = r.right - ((w + 10.) * scale) as i32;
    let y = r.bottom - ((h + 10.) * scale) as i32;
    window.set_outer_position(PhysicalPosition::new(x.max(r.left), y.max(r.top)));
    window.set_visible(true);
    if kind != "speed" {
        window.set_focus()
    }
}
fn html() -> String {
    let mut src = include_str!("../ui/index.html")
        .replace("/*STYLE*/", include_str!("../ui/style.css"))
        .replace("/*SCRIPT*/", include_str!("../ui/app.js"));
    for (key, data) in [
        ("BLANC", &include_bytes!("../../macos/Blanc.png")[..]),
        ("AMNEZIA", &include_bytes!("../../macos/Amnezia.png")[..]),
        ("WARPICON", &include_bytes!("../../macos/WARP.png")[..]),
    ] {
        src = src.replace(&format!("@{key}@"), &STANDARD.encode(data));
    }
    src
}
fn save(path: &PathBuf, value: &Value) {
    if let Ok(mut temp) = tempfile::NamedTempFile::new_in(path.parent().unwrap()) {
        if serde_json::to_writer(&mut temp, value).is_ok() {
            let _ = temp.persist(path);
        }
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
    let dir = PathBuf::from(std::env::var_os("LOCALAPPDATA").unwrap_or_default()).join("VPN Meter");
    if fs::create_dir_all(&dir).is_err() {
        failure("Нет доступа к папке настроек");
        return;
    }
    let state = dir.join("state.json");
    let events = EventLoopBuilder::<Value>::with_user_event().build();
    let proxy = events.create_proxy();
    let emit: Emit = Arc::new(move |v| {
        let _ = proxy.send_event(v);
    });
    let window = WindowBuilder::new()
        .with_title("VPN Meter")
        .with_decorations(false)
        .with_resizable(false)
        .with_skip_taskbar(true)
        .with_always_on_top(true)
        .with_inner_size(LogicalSize::new(434., 696.))
        .with_visible(smoke)
        .build(&events)
        .unwrap();
    let tray = TrayIconBuilder::new()
        .with_icon(Icon::from_resource(1, Some((32, 32))).unwrap())
        .with_tooltip("VPN Meter")
        .build()
        .unwrap();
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
    let net = Network::new();
    let mut active: Option<Stop> = None;
    let mut checking = false;
    let mut routing = false;
    let background = std::env::args().any(|s| s == "--background");
    let (send, t) = (emit.clone(), net.traffic.clone());
    thread::spawn(move || {
        let mut last = 0;
        loop {
            thread::sleep(Duration::from_secs(5));
            let mut power = SYSTEM_POWER_STATUS::default();
            unsafe {
                GetSystemPowerStatus(&mut power);
            }
            let adapter = adapter().map_or(0, |x| x.0);
            send(
                json!({"tick":true,"metered":metered(),"battery":power.ACLineStatus==0,"pathChange":last!=0&&last!=adapter,"online":adapter!=0,"rx":t.0.swap(0,Ordering::Relaxed),"tx":t.1.swap(0,Ordering::Relaxed)}),
            );
            last = adapter;
        }
    });
    events.run(move |event,_,flow|{
 *flow=ControlFlow::Wait;
 let mut v=match event{
 Event::WindowEvent{event:WindowEvent::CloseRequested,..}=>{window.set_visible(false);return}
 Event::UserEvent(data)=>data,_=>return};
 if v["finished"]==true{active=None}
 if v.get("update").is_some(){checking=false}
 if v.get("routeResult").is_some(){routing=false}
 if let Some(r)=v.get("request"){
 match r["cmd"].as_str().unwrap_or(""){
 "ready"=>{
 let saved=fs::read(&state).ok().and_then(|x|serde_json::from_slice::<Value>(&x).ok()).unwrap_or(json!({}));
 v=json!({"ready":true,"saved":saved,"version":update::VERSION,"login":login(None),"background":background,"smoke":smoke});
 if !smoke && !background{show(&window,"panel")}
 },
 "smoke" if smoke=>{std::process::exit(if r["ok"]==true{0}else{2})}
 "save"=>{save(&state,&r["data"]);return}
 "show"=>{show(&window,r["kind"].as_str().unwrap_or("panel"));return}
 "drag"=>{let _=window.drag_window();return}
 "exit"=>{*flow=ControlFlow::Exit;return}
 "login"=>v=json!({"login":login(r["enable"].as_bool())}),
 "notify"=>{let body=r["body"].as_str().unwrap_or("").to_owned();thread::spawn(move||{let _=toast(&body);});return}
 "tip"=>{let value=r["value"].as_str().unwrap_or("VPN Meter");let _=tray.set_tooltip(Some(value));return}
 "csv"=>{if let Some(path)=rfd::FileDialog::new().set_file_name("VPN Meter.csv").add_filter("CSV",&["csv"]).save_file(){if fs::write(path,r["text"].as_str().unwrap_or("")).is_err(){failure("Не удалось сохранить CSV")}}return}
 "route" if !routing&&active.is_none()=>{routing=true;let n=net.clone();let cb=emit.clone();thread::spawn(move||cb(json!({"routeResult":n.route().ok()})));return}
 "test"|"sites"|"stability" if active.is_none()=>{let stop=Arc::new(AtomicBool::new(false));active=Some(stop.clone());job(net.clone(),r.clone(),stop,emit.clone());return}
 "stop"=>{if let Some(flag)=&active{flag.store(true,Ordering::Relaxed)}return}
 "update" if !checking=>{checking=true;let cb=emit.clone();let install=r["install"]==true;thread::spawn(move||cb(json!({"update":update::check(install).unwrap_or_else(|e|e.to_string())})));return}
 _=>return
 }}
 if v["click"]=="panel"&&window.is_visible(){v["visible"]=json!(true)}
 let _=view.evaluate_script(&format!("window.receive({v})"));
 });
}
