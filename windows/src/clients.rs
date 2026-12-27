use crate::net::{DIRECT, UNKNOWN};
use std::collections::HashMap;

pub type Processes = HashMap<u32, (u32, String)>;
fn known(word: &str) -> Option<&'static str> {
    match word {
        "blanc" | "blancvpn" => Some("BlancVPN"),
        "warp" => Some("WARP"),
        "amnezia" | "amneziavpn" => Some("Amnezia"),
        "amneziawg" => Some("AmneziaWG"),
        "happ" | "happdesktop" | "happvpn" => Some("Happ"),
        "incy" | "incydesktop" | "incyvpn" => Some("INCY"),
        _ => None,
    }
}
#[cfg(windows)]
pub(crate) fn is_happ_adapter(name: &str) -> bool {
    name.split(|c: char| !c.is_ascii_alphanumeric())
        .any(|w| known(w) == Some("Happ"))
}
fn executable(exe: &str) -> Option<&'static str> {
    let stem = exe.strip_suffix(".exe")?;
    known(&stem.replace(['-', '_', ' '], ""))
}
pub fn proxy_port(config: &str) -> Option<u16> {
    let config = config.to_ascii_lowercase();
    let endpoint = if config.contains('=') {
        config
            .split(';')
            .find_map(|s| s.trim().strip_prefix("https="))?
    } else {
        config.as_str()
    };
    let (host, port) = endpoint
        .trim()
        .trim_start_matches("http://")
        .rsplit_once(':')?;
    if !matches!(host, "127.0.0.1" | "localhost" | "[::1]") {
        return None;
    }
    port.parse().ok().filter(|p| *p != 0)
}
pub fn classify(
    adapter: Option<&str>,
    processes: &Processes,
    proxy_owner: Option<u32>,
) -> (String, bool) {
    let zapret = processes
        .values()
        .any(|(_, exe)| matches!(exe.as_str(), "winws.exe" | "winws2.exe"));
    if let Some(mut pid) = proxy_owner {
        // Walk the proxy core's parents, never the command line or subscription.
        for _ in 0..4 {
            let Some((parent, exe)) = processes.get(&pid) else {
                break;
            };
            // A running service alone does not prove that Happ is active.
            if exe == "happd.exe" {
                return ("Happ".into(), zapret);
            }
            if let Some(name) = executable(exe) {
                return (name.into(), zapret);
            }
            pid = *parent;
        }
        return (UNKNOWN.into(), zapret);
    }
    let Some(text) = adapter else {
        return (UNKNOWN.into(), zapret);
    };
    let words = text.split(|c: char| !c.is_ascii_alphanumeric());
    if let Some(name) = words.clone().find_map(known) {
        return (name.into(), zapret);
    }
    if !words.clone().any(|w| {
        matches!(
            w,
            "tun"
                | "vpn"
                | "wireguard"
                | "wintun"
                | "tap"
                | "awg"
                | "tun2socks"
                | "xray"
                | "utun"
                | "tunnel"
        ) || w
            .strip_prefix("tun")
            .is_some_and(|s| s.parse::<u32>().is_ok())
    }) && !text.contains("sing-box")
    {
        return (DIRECT.into(), zapret);
    }
    let mut names = processes.values().filter_map(|(_, exe)| executable(exe));
    let first = names.next().unwrap_or(UNKNOWN);
    (
        if names.all(|n| n == first) {
            first
        } else {
            UNKNOWN
        }
        .into(),
        zapret,
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn tunnel_proxy_and_idle_clients() {
        let mut processes =
            Processes::from([(1, (0, "happ.exe".into())), (3, (1, "xray.exe".into()))]);
        assert_eq!(classify(Some("ethernet"), &processes, None).0, DIRECT);
        assert_eq!(classify(Some("wintun"), &processes, None).0, "Happ");
        processes.insert(2, (0, "incy-desktop.exe".into()));
        assert_eq!(classify(Some("wintun"), &processes, None).0, UNKNOWN);
        assert_eq!(classify(Some("incy-tun"), &processes, None).0, "INCY");
        assert_eq!(classify(Some("wi-fi"), &processes, Some(3)).0, "Happ");
        assert_eq!(classify(Some("wi-fi"), &processes, Some(2)).0, "INCY");
        assert_eq!(classify(Some("wi-fi"), &processes, Some(404)).0, UNKNOWN);
        assert_eq!(
            proxy_port("http=localhost:8000;https=127.0.0.1:9001"),
            Some(9001)
        );
        assert_eq!(proxy_port("http=localhost:8000"), None);
        assert_eq!(proxy_port("example.com:443"), None);
        let service = Processes::from([(4, (0, "happd.exe".to_string()))]);
        assert_eq!(classify(Some("ethernet"), &service, Some(4)).0, "Happ");
        assert_eq!(classify(Some("ethernet"), &service, None).0, DIRECT);
        assert_eq!(classify(Some("wintun"), &service, None).0, UNKNOWN);
    }
    #[test]
    fn zapret_is_an_independent_marker() {
        for process in ["winws.exe", "winws2.exe"] {
            let apps = Processes::from([(5, (0, process.to_string()))]);
            assert_eq!(
                classify(Some("ethernet"), &apps, None),
                (DIRECT.to_string(), true)
            );
            assert_eq!(
                classify(Some("happ tun"), &apps, None),
                ("Happ".to_string(), true)
            );
        }
        let other = Processes::from([(5, (0, "winws2-helper.exe".into()))]);
        assert!(!classify(Some("ethernet"), &other, None).1);
    }
}
