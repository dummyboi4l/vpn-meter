use reqwest::blocking::{Client, Response};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    io::Read,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    thread::sleep,
    time::{Duration, Instant},
};
pub type Result<T> = std::result::Result<T, String>;
pub const CF: &str = "https://speed.cloudflare.com/";
const SERVERS: [&str; 3] = [
    CF,
    "https://fra.speedtest.clouvider.net/backend/",
    "https://ams.speedtest.clouvider.net/backend/",
];
pub const NAMES: [&str; 3] = ["Cloudflare", "LibreSpeed · FRA", "LibreSpeed · AMS"];
pub const VPN: [&str; 6] = ["Happ", "INCY", "BlancVPN", "Amnezia", "AmneziaWG", "WARP"];
pub const DIRECT: &str = "Без VPN";
pub const UNKNOWN: &str = "Не определён";
pub type Emit = Arc<dyn Fn(Value) + Send + Sync>;
pub type Stop = Arc<AtomicBool>;
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Exit {
    pub ip: String,
    pub country: String,
    pub node: String,
    pub client: String,
    pub warp: bool,
    pub zapret: bool,
}
impl Exit {
    pub fn switched(&self, b: &Exit) -> bool {
        self.country != b.country
            || self.client != b.client
            || self.warp != b.warp
            || self.zapret != b.zapret
            || (self.ip != b.ip
                && !(self.client == "BlancVPN"
                    && !self.warp
                    && !["XX", "T1", ""].contains(&self.country.as_str())))
    }
}
pub fn plan(mode: &str) -> (usize, u64, u64, u64, u64) {
    match mode {
        "Задержка" => (5, 0, 0, 0, 0),
        "Быстрый" => (5, 24, 0, 3, 0),
        "Расширенный" => (21, 192, 48, 18, 12),
        _ => (11, 64, 16, 6, 4),
    }
}
#[derive(Clone, Default)]
pub struct Traffic(pub Arc<AtomicU64>, pub Arc<AtomicU64>);
#[derive(Clone)]
pub struct Network {
    pub client: Client,
    pub traffic: Traffic,
}
impl Network {
    pub fn new() -> Self {
        Self {
            client: Client::builder()
                .https_only(true)
                .connect_timeout(Duration::from_secs(4))
                .timeout(Duration::from_secs(10))
                .redirect(reqwest::redirect::Policy::none())
                .user_agent("VPNMeter/2.2")
                .build()
                .unwrap(),
            traffic: Traffic::default(),
        }
    }
    fn send(&self, url: &str, body: u64, timeout: u64) -> Result<Response> {
        let sep = if url.contains('?') { '&' } else { '?' };
        let url = format!(
            "{}{}r={}",
            url,
            sep,
            chrono::Utc::now().timestamp_nanos_opt().unwrap_or_default()
        );
        let request = if body > 0 {
            self.traffic.1.fetch_add(body, Ordering::Relaxed);
            self.client
                .post(url)
                .header("Content-Type", "application/octet-stream")
                .body(vec![17; body as usize])
        } else {
            self.client.get(url)
        };
        let response = request
            .header("Accept-Encoding", "identity")
            .timeout(Duration::from_secs(timeout))
            .send()
            .map_err(|e| {
                if e.is_timeout() {
                    "Тайм-аут"
                } else {
                    "Ошибка сети"
                }
            })?;
        let status = response.status();
        if !status.is_success() {
            return Err(format!("HTTP {}", status.as_u16()));
        }
        Ok(response)
    }
    fn block(&self, url: &str, bytes: u64, up: bool, stop: &Stop) -> Result<()> {
        let mut response = self.send(url, if up { bytes } else { 0 }, 10)?;
        if !up
            && response
                .headers()
                .get("Content-Type")
                .is_some_and(|v| v.as_bytes().starts_with(b"text/html"))
        {
            return Err("Вместо файла получен HTML".into());
        }
        let mut buf = [0u8; 65536];
        let mut total = 0;
        loop {
            cancel(stop)?;
            let n = response.read(&mut buf).map_err(|_| "Обрыв соединения")? as u64;
            if n == 0 {
                break;
            }
            self.traffic.0.fetch_add(n, Ordering::Relaxed);
            total += n;
            if total > if up { 8192 } else { bytes } {
                return Err("Лишние данные".into());
            }
        }
        if !up && total != bytes {
            return Err("Неполный ответ".into());
        }
        Ok(())
    }
    pub fn route(&self) -> Result<Exit> {
        let mut text = String::new();
        // A pooled connection can survive a VPN switch and report the old exit IP.
        Client::builder()
            .https_only(true)
            .redirect(reqwest::redirect::Policy::none())
            .timeout(Duration::from_secs(4))
            .build()
            .map_err(|_| "Ошибка сети")?
            .get(format!(
                "{CF}cdn-cgi/trace?r={}",
                chrono::Utc::now().timestamp_millis()
            ))
            .send()
            .and_then(Response::error_for_status)
            .map_err(|_| "Сбой проверки сети")?
            .take(8192)
            .read_to_string(&mut text)
            .map_err(|_| "Сбой проверки сети")?;
        self.traffic
            .0
            .fetch_add(text.len() as u64, Ordering::Relaxed);
        let get = |k: &str| {
            text.lines()
                .find_map(|line| line.strip_prefix(k))
                .unwrap_or("")
                .trim()
                .to_string()
        };
        let (client, zapret) = crate::platform::detect();
        let mut r = Exit {
            zapret,
            ip: get("ip="),
            country: get("loc="),
            node: get("colo="),
            warp: matches!(get("warp=").as_str(), "on" | "plus"),
            client,
        };
        if r.ip.parse::<std::net::IpAddr>().is_err() || r.country.len() != 2 || r.node.is_empty() {
            return Err("Маршрут не подтверждён".into());
        }
        if r.warp {
            r.client = "WARP".into()
        }
        Ok(r)
    }
    pub fn site(&self, host: &str) -> Value {
        let start = Instant::now();
        if !domain(host) {
            return json!({"ok":false,"text":"Неверный домен"});
        }
        match self
            .client
            .head(format!("https://{host}/"))
            .timeout(Duration::from_secs(5))
            .send()
        {
            Ok(r) if r.status().is_success() || r.status().is_redirection() => {
                json!({"ok":true,"text":format!("{} мс",start.elapsed().as_millis())})
            }
            Ok(r) => json!({"ok":false,"text":format!("HTTP {}",r.status().as_u16())}),
            Err(_) => json!({"ok":false,"text":"Нет ответа"}),
        }
    }
    pub fn ping(&self, idx: usize, stop: &Stop) -> Result<f64> {
        let start = Instant::now();
        if idx == 0 {
            self.block(&format!("{CF}__down?bytes=1"), 1, false, stop)?
        } else {
            self.block(&format!("{}empty.php", SERVERS[idx]), 0, false, stop)?
        }
        Ok(start.elapsed().as_secs_f64() * 1000.)
    }
}
pub fn domain(host: &str) -> bool {
    let last = host.split('.').next_back().unwrap_or("");
    host.len() < 254
        && host.contains('.')
        && last.len() > 1
        && last.bytes().all(|b| b.is_ascii_alphabetic())
        && !matches!(last, "local" | "internal" | "localhost")
        && host.split('.').all(|s| {
            !s.is_empty()
                && s.len() <= 63
                && !s.starts_with('-')
                && !s.ends_with('-')
                && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
}
pub fn cancel(stop: &Stop) -> Result<()> {
    if stop.load(Ordering::Relaxed) {
        Err("Остановлено".into())
    } else {
        Ok(())
    }
}
pub struct Test<'a> {
    pub net: &'a Network,
    pub stop: &'a Stop,
    pub emit: &'a Emit,
    pub server: usize,
    pub fallback: bool,
}
impl Test<'_> {
    pub fn latency(&mut self, probes: usize) -> Result<(f64, f64)> {
        let mut err = "Сервер недоступен".into();
        for i in 0..if self.fallback { 3 } else { 1 } {
            let mut samples = Vec::new();
            for j in 0..probes {
                cancel(self.stop)?;
                match self.net.ping(i, self.stop) {
                    Ok(x) => {
                        samples.push(x);
                        (self.emit)(
                            json!({"stage":"Задержка","sample":x,"new":j==0,"progress":0.1+0.2*j as f64/probes as f64}),
                        )
                    }
                    Err(e) => {
                        err = e;
                        break;
                    }
                }
                if j + 1 < probes {
                    sleep(Duration::from_millis(70))
                }
            }
            if samples.len() >= 3 {
                self.server = i;
                let jitter = samples.windows(2).map(|v| (v[0] - v[1]).abs()).sum::<f64>()
                    / (samples.len() - 1) as f64;
                samples.sort_by(f64::total_cmp);
                return Ok((samples[samples.len() / 2], jitter));
            }
        }
        Err(err)
    }
    pub fn speed(&mut self, up: bool, mb: u64, secs: u64) -> Result<Option<f64>> {
        if mb == 0 {
            return Ok(None);
        }
        let mut left = mb * 1_000_000;
        let mut err = "Нет ответа".into();
        for i in self.server..if self.fallback { 3 } else { 1 } {
            let block = if i == 0 {
                1
            } else if up {
                256000
            } else {
                1048576
            };
            let mut size = if up { 128000 } else { 256000 };
            let mut cap = if up { 4000000 } else { 6000000 };
            let mut total = 0;
            let mut elapsed = 0.;
            let mut reduced = false;
            while left >= block && elapsed < secs as f64 {
                cancel(self.stop)?;
                let n = (size.max(block).min(left) / block) * block;
                left -= n;
                let path = match (i, up) {
                    (0, true) => "__up".to_string(),
                    (0, false) => format!("__down?bytes={n}"),
                    (_, true) => "empty.php".into(),
                    _ => format!("garbage.php?ckSize={}", n / block),
                };
                let start = Instant::now();
                if let Err(e) = self
                    .net
                    .block(&format!("{}{path}", SERVERS[i]), n, up, self.stop)
                {
                    cancel(self.stop)?;
                    if i == 0 && !reduced && (e == "HTTP 403" || e == "HTTP 413" || e == "Тайм-аут")
                    {
                        reduced = true;
                        cap = 1_000_000;
                        size = 128000;
                        continue;
                    }
                    err = e;
                    break;
                }
                let duration = start.elapsed().as_secs_f64().max(0.001);
                elapsed += duration;
                total += n;
                let rate = n as f64 / duration;
                let part = (elapsed / secs as f64)
                    .max(1. - left as f64 / (mb as f64 * 1e6))
                    .min(1.);
                (self.emit)(
                    json!({"stage":if up{"Отдача"}else{"Загрузка"},"sample":rate/1e6,"progress":if up{0.68+0.25*part}else{0.3+0.38*part}}),
                );
                size = ((rate * 0.85) as u64).clamp(64000, cap);
            }
            if total > 0 {
                self.server = i;
                return Ok(Some(total as f64 / 1e6 / elapsed));
            }
        }
        Err(err)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn budgets() {
        assert_eq!(plan("Расширенный"), (21, 192, 48, 18, 12));
        assert_eq!(plan("Полный"), (11, 64, 16, 6, 4));
        assert_eq!(plan("Быстрый").1, 24);
        assert_eq!(plan("Задержка").1, 0)
    }
    #[test]
    fn rotation() {
        let a = Exit {
            client: "BlancVPN".into(),
            country: "CH".into(),
            ..Exit::default()
        };
        let mut b = a.clone();
        b.ip = "::1".into();
        assert!(!a.switched(&b));
        b.zapret = true;
        assert!(a.switched(&b));
        b.zapret = false;
        b.country = "DE".into();
        assert!(a.switched(&b));
        b.client = DIRECT.into();
        assert!(a.switched(&b))
    }
    #[test]
    fn names() {
        assert!(domain("github.com"));
        for host in [
            "localhost",
            "192.168.1.1",
            "site.org/path",
            "a.local",
            "a:test.net",
            "a@b.io",
        ] {
            assert!(!domain(host))
        }
    }
}
