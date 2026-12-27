use reqwest::{Client, Response};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    future::Future,
    sync::{
        Arc, LazyLock, OnceLock,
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
    // An IP-only change outside BlancVPN is still unverified. The UI may
    // display the numbers temporarily, never store or rank them.
    pub fn ip_only_change(&self, b: &Exit) -> bool {
        self.ip != b.ip
            && self.client == b.client
            && self.country == b.country
            && !["XX", "T1", ""].contains(&self.country.as_str())
            && self.node == b.node
            && self.warp == b.warp
            && self.zapret == b.zapret
    }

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
const ROUTE_FIRST: Duration = Duration::from_millis(1900);
const ROUTE_TOTAL: Duration = Duration::from_millis(3500);
const BLOCK_LIMIT: Duration = Duration::from_millis(2800);

// Reserve time for backups, but let the last LibreSpeed endpoint complete
// its mandatory 1 MiB first chunk on a slower link. Never extend the phase.
fn block_timeout(remaining: Duration, first: bool, backup: bool, libre_down: bool) -> Duration {
    if first && backup {
        (remaining / 2)
            .max(Duration::from_millis(750))
            .min(remaining)
            .min(BLOCK_LIMIT)
    } else if libre_down && first {
        remaining.min(Duration::from_millis(4200))
    } else {
        remaining.min(BLOCK_LIMIT)
    }
}

// Avoid starting a last block that cannot fit in the time left. Use completed
// requests only. LibreSpeed requires whole binary chunks for downloads.
fn tail_size(request: u64, unit: u64, rate: f64, remaining: Duration) -> u64 {
    if remaining < Duration::from_millis(350) {
        return 0;
    }
    let available = remaining.saturating_sub(Duration::from_millis(120));
    let fit = (rate * available.as_secs_f64() * 0.8) as u64;
    let size = request.min(fit) / unit * unit;
    if size < 32_000 { 0 } else { size }
}

fn median(sorted: &[f64]) -> f64 {
    let mid = sorted.len() / 2;
    if sorted.len().is_multiple_of(2) {
        (sorted[mid - 1] + sorted[mid]) * 0.5
    } else {
        sorted[mid]
    }
}

// Own the I/O runtime for the entire process. A timed-out DNS or proxy task must
// not hold up the caller while a per-request runtime shuts down.
static IO: LazyLock<std::io::Result<tokio::runtime::Runtime>> = LazyLock::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
});

// Keep the same in-flight future across cancellation checks, including during
// DNS, connection setup and header waits. A tick must never resend a request.
fn run_io<T>(
    stop: Option<&Stop>,
    timeout: Duration,
    task: impl Future<Output = Result<T>>,
) -> Result<T> {
    let runtime = IO
        .as_ref()
        .map_err(|_| "Не удалось запустить сетевой модуль".to_owned())?;
    runtime.block_on(async {
        let deadline = tokio::time::Instant::now() + timeout;
        let mut task = std::pin::pin!(task);
        loop {
            let until = if let Some(flag) = stop {
                cancel(flag)?;
                deadline.min(tokio::time::Instant::now() + Duration::from_millis(60))
            } else {
                deadline
            };
            match tokio::time::timeout_at(until, task.as_mut()).await {
                Ok(value) => return value,
                Err(_) if until == deadline => return Err("Тайм-аут".into()),
                Err(_) => continue,
            }
        }
    })
}

#[derive(Clone, Default)]
pub struct Traffic(pub Arc<AtomicU64>, pub Arc<AtomicU64>);
#[derive(Clone, Default)]
pub struct Network {
    client: OnceLock<Result<Client>>,
    pub traffic: Traffic,
    #[cfg(windows)]
    pub(crate) vpn_adapter: Option<u32>,
    // Per-job counters. Only sequential measurement requests are reported.
    #[cfg(all(windows, feature = "diagnostics"))]
    dns: Arc<AtomicU64>,
    #[cfg(all(windows, feature = "diagnostics"))]
    headers: Arc<AtomicU64>,
}

fn request_error(error: reqwest::Error) -> String {
    if error.is_timeout() {
        "Тайм-аут".into()
    } else if let Some(status) = error.status() {
        format!("HTTP {}", status.as_u16())
    } else if error.is_body() {
        "Обрыв соединения".into()
    } else {
        "Ошибка сети".into()
    }
}

fn is_html(response: &Response) -> bool {
    response
        .headers()
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|header| header.to_str().ok())
        .and_then(|header| header.split(';').next())
        .is_some_and(|mime| {
            mime.trim().eq_ignore_ascii_case("text/html")
                || mime.trim().eq_ignore_ascii_case("application/xhtml+xml")
        })
}

fn transient(error: &str) -> bool {
    matches!(
        error,
        "Тайм-аут" | "Ошибка сети" | "Обрыв соединения" | "Неполный ответ"
    )
}

impl Network {
    pub fn fresh(&self) -> Self {
        Self {
            traffic: self.traffic.clone(),
            ..Self::default()
        }
    }

    // Build off the UI thread when the job first needs a connection.
    // The next job reads the current proxy settings even after an init error.
    fn client(&self) -> Result<&Client> {
        self.client
            .get_or_init(|| self.builder().build().map_err(request_error))
            .as_ref()
            .map_err(Clone::clone)
    }

    fn builder(&self) -> reqwest::ClientBuilder {
        let builder = Client::builder();
        #[cfg(windows)]
        let builder = if crate::platform::happ_tunnel() {
            builder.dns_resolver(Arc::new(crate::resolver::TunnelDns {
                #[cfg(feature = "diagnostics")]
                dns: self.dns.clone(),
            }))
        } else {
            builder
        };
        builder
            .https_only(true)
            .connect_timeout(Duration::from_secs(2))
            .redirect(reqwest::redirect::Policy::none())
            .user_agent("VPNMeter/2.2")
    }

    #[cfg(all(windows, feature = "diagnostics"))]
    fn begin_probe(&self) -> Instant {
        self.dns.store(0, Ordering::Relaxed);
        self.headers.store(0, Ordering::Relaxed);
        Instant::now()
    }

    #[cfg(all(windows, feature = "diagnostics"))]
    pub fn timing(&self) -> Value {
        let dns = self.dns.load(Ordering::Relaxed);
        let headers = self.headers.load(Ordering::Relaxed).checked_sub(1);
        json!({
            "dns_ms": if dns==u64::MAX { None } else { dns.checked_sub(1) },
            "headers_ms":headers,
            "stage": if headers.is_some() {"response"} else if dns==u64::MAX {"dns"} else {"connect_or_headers"}
        })
    }

    fn block(&self, url: &str, bytes: u64, up: bool, stop: &Stop, timeout: Duration) -> Result<()> {
        self.block_window(url, bytes, up, stop, timeout, timeout)
    }

    fn block_window(
        &self,
        url: &str,
        bytes: u64,
        up: bool,
        stop: &Stop,
        first: Duration,
        total: Duration,
    ) -> Result<()> {
        // A VPN-only job must not start another block after the underlying
        // Windows route changes, even between two five-second system ticks.
        #[cfg(windows)]
        if let Some(expected) = self.vpn_adapter
            && Some(expected) != crate::platform::adapter_index()
        {
            stop.store(true, Ordering::Relaxed);
            return Err("Остановлено".into());
        }
        run_io(
            Some(stop),
            total,
            self.transfer(url, bytes, up, stop, first),
        )
    }

    async fn transfer(
        &self,
        url: &str,
        bytes: u64,
        up: bool,
        stop: &Stop,
        first: Duration,
    ) -> Result<()> {
        let startup_limit = tokio::time::Instant::now() + first;
        #[cfg(all(windows, feature = "diagnostics"))]
        let started = self.begin_probe();
        let libre_empty = url.ends_with("/empty.php") && (up || bytes == 0);
        let sep = if url.contains('?') { '&' } else { '?' };
        let url = format!(
            "{}{}r={}",
            url,
            sep,
            chrono::Utc::now().timestamp_nanos_opt().unwrap_or_default()
        );
        let client = self.client()?;
        let request = if up {
            self.traffic.1.fetch_add(bytes, Ordering::Relaxed);
            client
                .post(url)
                .header("Content-Type", "application/octet-stream")
                .body(vec![17; bytes as usize])
        } else {
            client.get(url)
        };
        let request = request.header("Accept-Encoding", "identity").send();
        let mut response = tokio::time::timeout_at(startup_limit, request)
            .await
            .map_err(|_| "Тайм-аут".to_owned())?
            .map_err(request_error)?;
        #[cfg(all(windows, feature = "diagnostics"))]
        self.headers
            .store(started.elapsed().as_millis() as u64 + 1, Ordering::Relaxed);
        if !response.status().is_success() {
            return Err(format!("HTTP {}", response.status().as_u16()));
        }
        let html = is_html(&response);
        if html && !libre_empty {
            return Err("Вместо файла получен HTML".into());
        }
        let limit = if up { 8192 } else { bytes };
        let mut total = 0;
        loop {
            let next = if total == 0 {
                tokio::time::timeout_at(startup_limit, response.chunk())
                    .await
                    .map_err(|_| "Тайм-аут".to_owned())?
            } else {
                response.chunk().await
            };
            let Some(chunk) = next.map_err(request_error)? else {
                break;
            };
            cancel(stop)?;
            let received = chunk.len() as u64;
            self.traffic.0.fetch_add(received, Ordering::Relaxed);
            total += received;
            // LibreSpeed empty.php legitimately has a text/html header and an empty body.
            if html && total > 0 {
                return Err("Вместо файла получен HTML".into());
            }
            if total > limit {
                return Err("Лишние данные".into());
            }
        }
        if !up && total != bytes {
            return Err("Неполный ответ".into());
        }
        Ok(())
    }

    pub fn route(&self) -> Result<Exit> {
        self.fresh()
            .route_attempt(None, Duration::from_millis(2400))
    }

    pub fn measurement_route(&self, stop: &Stop) -> (Result<Exit>, u32) {
        if let Err(error) = cancel(stop) {
            return (Err(error), 0);
        }
        let started = Instant::now();
        let first = self.route_attempt(Some(stop), ROUTE_FIRST);
        if !first.as_ref().err().is_some_and(|error| transient(error)) {
            return (first, 1);
        }
        if let Err(error) = cancel(stop) {
            return (Err(error), 1);
        }
        let remaining = ROUTE_TOTAL.saturating_sub(started.elapsed());
        if remaining < Duration::from_millis(300) {
            return (first, 1);
        }
        (self.route_attempt(Some(stop), remaining), 2)
    }

    fn route_attempt(&self, stop: Option<&Stop>, timeout: Duration) -> Result<Exit> {
        let trace = run_io(stop, timeout, self.trace())?;
        let (client, zapret) = crate::platform::detect();
        parse_trace(&trace, client, zapret)
    }

    async fn trace(&self) -> Result<String> {
        #[cfg(all(windows, feature = "diagnostics"))]
        let started = self.begin_probe();
        // The initial trace warms this job's pool. Background and final
        // traces always get a separate client to observe a new route/proxy.
        let client = self.client()?;
        let mut response = client
            .get(format!(
                "{CF}cdn-cgi/trace?r={}",
                chrono::Utc::now().timestamp_millis()
            ))
            .header("Cache-Control", "no-cache")
            .send()
            .await
            .map_err(request_error)?;
        #[cfg(all(windows, feature = "diagnostics"))]
        self.headers
            .store(started.elapsed().as_millis() as u64 + 1, Ordering::Relaxed);
        if !response.status().is_success() {
            return Err(format!("HTTP {}", response.status().as_u16()));
        }
        if is_html(&response) {
            return Err("Вместо файла получен HTML".into());
        }
        let mut body = Vec::new();
        while let Some(chunk) = response.chunk().await.map_err(request_error)? {
            self.traffic
                .0
                .fetch_add(chunk.len() as u64, Ordering::Relaxed);
            if body.len() + chunk.len() > 8192 {
                return Err("Лишние данные".into());
            }
            body.extend_from_slice(&chunk);
        }
        String::from_utf8(body).map_err(|_| "Маршрут не подтверждён".into())
    }

    pub fn site(&self, host: &str, stop: &Stop) -> Value {
        let start = Instant::now();
        if !domain(host) {
            return json!({"ok":false,"text":"Неверный домен"});
        }
        let response = run_io(Some(stop), Duration::from_secs(5), async {
            self.client()?
                .head(format!("https://{host}/"))
                .send()
                .await
                .map_err(request_error)
        });
        match response {
            Ok(r) if r.status().is_success() || r.status().is_redirection() => {
                json!({"ok":true,"text":format!("{} мс",start.elapsed().as_millis())})
            }
            Ok(r) => json!({"ok":false,"text":format!("HTTP {}",r.status().as_u16())}),
            Err(_) => json!({"ok":false,"text":"Нет ответа"}),
        }
    }

    pub fn ping(&self, idx: usize, stop: &Stop, timeout: Duration) -> Result<f64> {
        let start = Instant::now();
        let (path, size) = if idx == 0 {
            ("__down?bytes=1", 1)
        } else {
            ("empty.php", 0)
        };
        self.block(
            &format!("{}{path}", SERVERS[idx]),
            size,
            false,
            stop,
            timeout,
        )?;
        Ok(start.elapsed().as_secs_f64() * 1000.)
    }
}

fn parse_trace(text: &str, client: String, zapret: bool) -> Result<Exit> {
    let get = |k: &str| {
        text.lines()
            .find_map(|line| line.strip_prefix(k))
            .unwrap_or("")
            .trim()
            .to_string()
    };
    let ip = get("ip=");
    let country = get("loc=");
    let node = get("colo=");
    if ip.parse::<std::net::IpAddr>().is_err()
        || country.len() != 2
        || (country != "T1" && !country.bytes().all(|b| b.is_ascii_uppercase()))
        || node.is_empty()
        || node.len() > 8
        || !node.bytes().all(|b| b.is_ascii_alphanumeric())
    {
        return Err("Маршрут не подтверждён".into());
    }
    let warp = matches!(get("warp=").as_str(), "on" | "plus");
    Ok(Exit {
        ip,
        country,
        node,
        client: if warp { "WARP".into() } else { client },
        warp,
        zapret,
    })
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
// On a high-RTT tunnel the initial small request mostly measures latency.
// Grow gradually while responses are healthy, even if the initial rate is low.
fn next_size(bytes: u64, seconds: f64, cap: u64) -> u64 {
    let target = (bytes as f64 * 0.70 / seconds) as u64;
    let floor = if seconds < 1.0 {
        (bytes * 2).min(512_000)
    } else {
        64_000
    };
    target.max(floor).min(cap)
}

#[derive(Debug)]
pub struct Rate {
    pub mb_per_sec: f64,
    pub blocks: u32,
    pub server: usize,
    early_failure: bool,
}

impl Rate {
    // A lone block may be only the initial 64 kB request, dominated by setup.
    pub fn reliable(&self) -> bool {
        self.blocks >= 2 && !self.early_failure
    }
}

pub struct Test<'a> {
    pub net: &'a Network,
    pub stop: &'a Stop,
    pub emit: &'a Emit,
    pub server: usize,
    pub fallback: bool,
    pub limited: [bool; NAMES.len()],
}
impl Test<'_> {
    fn report(&mut self, phase: &str, idx: usize, error: &str, elapsed: Duration) {
        if error == "HTTP 429" {
            self.limited[idx] = true;
        }
        #[cfg(all(windows, feature = "diagnostics"))]
        (self.emit)(
            json!({"blockProbe":phase,"timing":self.net.timing(),"server":NAMES[idx],"outcome":error,"ms":elapsed.as_millis()}),
        );
        #[cfg(not(all(windows, feature = "diagnostics")))]
        let _ = (phase, idx, error, elapsed);
    }

    pub fn latency(&mut self, probes: usize) -> Result<(f64, f64)> {
        let limit = Duration::from_secs(if probes > 11 { 8 } else { 6 });
        let started = Instant::now();
        let mut err = "Сервер недоступен".into();
        (self.emit)(json!({"stage":"Проверка задержки","progress":0.1}));
        for i in 0..if self.fallback { SERVERS.len() } else { 1 } {
            if self.limited[i] {
                err = "HTTP 429".into();
                continue;
            }
            let mut samples = Vec::new();
            let mut retried = false;
            while samples.len() < probes {
                let j = samples.len();
                cancel(self.stop)?;
                let remaining = limit.saturating_sub(started.elapsed());
                if remaining < Duration::from_millis(150) {
                    break;
                }
                let timeout = remaining.min(Duration::from_millis(1700));
                let attempt = Instant::now();
                match self.net.ping(i, self.stop, timeout) {
                    Ok(x) => {
                        #[cfg(all(windows, feature = "diagnostics"))]
                        if samples.is_empty() {
                            self.report("latency", i, "ok", attempt.elapsed());
                        }
                        samples.push(x);
                        (self.emit)(
                            json!({"stage":"Задержка","sample":x,"new":j==0,"progress":0.1+0.2*j as f64/probes as f64}),
                        )
                    }
                    Err(e) => {
                        cancel(self.stop)?;
                        self.report("latency", i, &e, attempt.elapsed());
                        err = e;
                        // Rescue a short series after one dropped response. If a
                        // node has not answered at all, prefer a backup instead.
                        if !retried
                            && samples.len() < 3
                            && transient(&err)
                            && (!samples.is_empty() || !self.fallback)
                            && !(probes == 5
                                && self.fallback
                                && i + 1 < SERVERS.len()
                                && err == "Тайм-аут")
                        {
                            retried = true;
                            continue;
                        }
                        break;
                    }
                }
                if j + 1 < probes && started.elapsed() + Duration::from_millis(150) < limit {
                    sleep(Duration::from_millis(65));
                }
            }
            if samples.len() >= 3 {
                self.server = i;
                let jitter = samples.windows(2).map(|v| (v[0] - v[1]).abs()).sum::<f64>()
                    / (samples.len() - 1) as f64;
                samples.sort_by(f64::total_cmp);
                return Ok((median(&samples), jitter));
            }
        }
        Err(err)
    }

    pub fn speed(&mut self, up: bool, mb: u64, secs: u64) -> Result<Option<Rate>> {
        self.speed_from(up, mb, secs, &SERVERS)
    }

    fn speed_from(
        &mut self,
        up: bool,
        mb: u64,
        secs: u64,
        servers: &[&str; 3],
    ) -> Result<Option<Rate>> {
        if mb == 0 {
            return Ok(None);
        }
        let phase = if up { "upload" } else { "download" };
        let stage = if up {
            "Отдача"
        } else {
            "Загрузка"
        };
        let phase_progress = if up { 0.68 } else { 0.30 };
        (self.emit)(json!({"stage":stage,"progress":phase_progress}));
        let phase_start = Instant::now();
        let limit = Duration::from_secs(secs);
        let mut left = mb * 1_000_000;
        let mut err = "Нет ответа".into();
        // Prefer the working node, but a failed latency probe does not imply
        // that the same node cannot serve a download or accept an upload.
        let preferred = if self.fallback { self.server } else { 0 };
        let limited = self.limited;
        let fallback = self.fallback;
        let mut order = std::iter::once(preferred)
            .chain((0..servers.len()).filter(|i| fallback && *i != preferred))
            .filter(|&i| !limited[i])
            .peekable();
        if order.peek().is_none() {
            return Err("HTTP 429".into());
        }
        let mut estimate = None;
        while let Some(i) = order.next() {
            // A quick test can spend half its 3 seconds on one failed connection.
            // Credit only lost startup time, once per phase, never extra bytes.
            let grace = if secs == 3 {
                phase_start.elapsed().min(Duration::from_millis(1500))
            } else {
                Duration::ZERO
            };
            let deadline = limit + grace;
            let block = if i == 0 {
                1
            } else if up {
                256000
            } else {
                1048576
            };
            let mut size = 64000;
            let mut cap = if up { 4000000 } else { 6000000 };
            let mut total = 0;
            let mut blocks = 0;
            let mut elapsed = 0.;
            let mut reduced = false;
            let mut early_failure = false;
            while left >= block {
                cancel(self.stop)?;
                let remaining = deadline.saturating_sub(phase_start.elapsed());
                if remaining < Duration::from_millis(150) {
                    break;
                }
                let mut n = (size.max(block).min(left) / block) * block;
                if blocks >= 2 && remaining < Duration::from_millis(850) {
                    n = tail_size(n, block, total as f64 / elapsed, remaining);
                    if n == 0 {
                        break;
                    }
                }
                left -= n;
                let path = match (i, up) {
                    (0, true) => "__up".to_string(),
                    (0, false) => format!("__down?bytes={n}"),
                    (_, true) => "empty.php".into(),
                    _ => format!("garbage.php?ckSize={}", n / block),
                };
                let started = Instant::now();
                let timeout =
                    block_timeout(remaining, total == 0, order.peek().is_some(), i != 0 && !up);
                // Keep a short time to first byte, but don't discard a
                // streaming 1 MiB reserve block just to open another socket.
                let body_limit = if i != 0 && !up && total == 0 {
                    block_timeout(remaining, true, false, true)
                } else {
                    timeout
                };
                if let Err(e) = self.net.block_window(
                    &format!("{}{path}", servers[i]),
                    n,
                    up,
                    self.stop,
                    timeout,
                    body_limit,
                ) {
                    cancel(self.stop)?;
                    // A deadline on a trailing, incomplete block is not
                    // evidence that the server was down.
                    let budget_end =
                        blocks > 0 && e == "Тайм-аут" && phase_start.elapsed() >= deadline;
                    self.report(
                        phase,
                        i,
                        if budget_end {
                            "Лимит этапа"
                        } else {
                            &e
                        },
                        started.elapsed(),
                    );
                    err = e;
                    let too_large =
                        i == 0 && n > 64000 && matches!(err.as_str(), "HTTP 403" | "HTTP 413");
                    // Two small warm-up blocks followed by a stalled transfer
                    // are not enough to rank an otherwise unfinished phase.
                    early_failure = !budget_end && blocks <= 2;
                    let interrupted = early_failure
                        && blocks > 0
                        && transient(&err)
                        && deadline.saturating_sub(phase_start.elapsed())
                            >= Duration::from_millis(350);
                    if !reduced && (too_large || interrupted) {
                        reduced = true;
                        cap = cap.min((n / 2).clamp(64000, 1_000_000));
                        size = 64000;
                        continue;
                    }
                    break;
                }
                let duration = started.elapsed().as_secs_f64().max(0.001);
                #[cfg(all(windows, feature = "diagnostics"))]
                if blocks == 0 {
                    self.report(phase, i, "ok", started.elapsed());
                }
                early_failure = false;
                elapsed += duration;
                total += n;
                blocks += 1;
                let rate = n as f64 / duration;
                let part = (phase_start.elapsed().as_secs_f64() / deadline.as_secs_f64())
                    .max(1. - left as f64 / (mb as f64 * 1e6))
                    .min(1.);
                (self.emit)(json!({"stage":stage,"sample":rate/1e6,"new":blocks==1,
                    "progress":phase_progress + (if up {0.25} else {0.38}) * part}));
                size = next_size(n, duration, cap);
            }
            if total > 0 {
                self.server = i;
                let rate = Rate {
                    mb_per_sec: total as f64 / 1e6 / elapsed,
                    blocks,
                    server: i,
                    early_failure,
                };
                if rate.reliable() || order.peek().is_none() {
                    return Ok(Some(rate));
                }
                // Only switch on an estimate. Never mix measurements from
                // different nodes or replenish the byte budget. If all other
                // nodes fail before a block, preserve the last usable series.
                estimate = Some(rate);
            }
        }
        estimate.map(Some).ok_or(err)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;

    fn endpoint(response: &'static [u8], pause: Duration) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(2)))
                .unwrap();
            let _ = stream.read(&mut [0; 1024]);
            if !pause.is_zero() {
                sleep(pause);
            }
            let _ = stream.write_all(response);
        });
        format!("http://{address}/empty.php")
    }

    fn fixture_network() -> Network {
        Network {
            client: OnceLock::from(Ok(Client::builder().no_proxy().build().unwrap())),
            ..Network::default()
        }
    }

    #[test]
    fn empty_librespeed_response_is_not_mistaken_for_an_html_page() {
        let net = fixture_network();
        let stop = Arc::new(AtomicBool::new(false));
        let limit = Duration::from_secs(2);
        const EMPTY: &[u8] = b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=UTF-8\r\nContent-Length: 0\r\n\r\n";
        const PAGE: &[u8] =
            b"HTTP/1.1 200 OK\r\nContent-Type: Text/HTML\r\nContent-Length: 12\r\n\r\n<h1>Bad</h1>";
        const BYTE: &[u8] = b"HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 1\r\n\r\na";
        assert!(
            net.block(&endpoint(EMPTY, Duration::ZERO), 0, false, &stop, limit)
                .is_ok()
        );
        assert!(
            net.block(&endpoint(EMPTY, Duration::ZERO), 300, true, &stop, limit)
                .is_ok()
        );
        assert_eq!(
            net.block(&endpoint(PAGE, Duration::ZERO), 0, false, &stop, limit)
                .unwrap_err(),
            "Вместо файла получен HTML"
        );
        assert_eq!(
            net.block(&endpoint(PAGE, Duration::ZERO), 12, false, &stop, limit)
                .unwrap_err(),
            "Вместо файла получен HTML"
        );
        let upload = endpoint(EMPTY, Duration::ZERO).replace("empty.php", "__up");
        assert_eq!(
            net.block(&upload, 300, true, &stop, limit).unwrap_err(),
            "Вместо файла получен HTML"
        );
        assert!(
            net.block(&endpoint(BYTE, Duration::ZERO), 1, false, &stop, limit)
                .is_ok()
        );
    }

    #[test]
    fn reserve_window_requires_body_progress_and_keeps_a_hard_deadline() {
        let net = fixture_network();
        let stop = Arc::new(AtomicBool::new(false));
        let serve = |first: bool| {
            let l = TcpListener::bind("127.0.0.1:0").unwrap();
            let url = format!("http://{}/block", l.local_addr().unwrap());
            std::thread::spawn(move || {
                let (mut stream, _) = l.accept().unwrap();
                let _ = stream.read(&mut [0; 1024]);
                stream
                    .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n")
                    .unwrap();
                if first {
                    stream.write_all(b"a").unwrap();
                }
                sleep(Duration::from_millis(450));
                let _ = stream.write_all(if first { b"b" } else { b"ab" });
            });
            url
        };
        let ms = Duration::from_millis;
        assert!(
            net.block_window(&serve(true), 2, false, &stop, ms(250), ms(1200))
                .is_ok()
        );
        assert_eq!(
            net.block_window(&serve(false), 2, false, &stop, ms(180), ms(1200))
                .unwrap_err(),
            "Тайм-аут"
        );
        assert_eq!(
            net.block_window(&serve(true), 2, false, &stop, ms(150), ms(240))
                .unwrap_err(),
            "Тайм-аут"
        );
    }
    #[test]
    fn a_slow_block_respects_its_wall_clock_deadline() {
        let net = fixture_network();
        LazyLock::force(&IO);
        let stop = Arc::new(AtomicBool::new(false));
        let url = endpoint(
            b"HTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\na",
            Duration::from_millis(900),
        );
        let started = Instant::now();
        assert_eq!(
            net.block(&url, 1, false, &stop, Duration::from_millis(150))
                .unwrap_err(),
            "Тайм-аут"
        );
        assert!(started.elapsed() < Duration::from_millis(750));
    }

    #[test]
    fn stop_interrupts_header_wait_and_next_job_works() {
        let net = fixture_network();
        LazyLock::force(&IO);
        let stop = Arc::new(AtomicBool::new(false));
        let flag = stop.clone();
        const OK: &[u8] = b"HTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\na";
        let url = endpoint(OK, Duration::from_millis(1100));
        std::thread::spawn(move || {
            sleep(Duration::from_millis(80));
            flag.store(true, Ordering::Relaxed);
        });
        let started = Instant::now();
        let timeout = Duration::from_secs(2);
        assert_eq!(
            net.block(&url, 1, false, &stop, timeout).unwrap_err(),
            "Остановлено"
        );
        assert!(started.elapsed() < Duration::from_millis(700));
        let next = Arc::new(AtomicBool::new(false));
        assert!(
            net.block(&endpoint(OK, Duration::ZERO), 1, false, &next, timeout)
                .is_ok()
        );
    }

    #[test]
    fn delayed_and_incorrect_lengths() {
        const BYTE: &[u8] = b"HTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\na";
        let net = fixture_network();
        let stop = Arc::new(AtomicBool::new(false));
        let timeout = Duration::from_secs(2);
        assert!(
            net.block(
                &endpoint(BYTE, Duration::from_millis(190)),
                1,
                false,
                &stop,
                timeout
            )
            .is_ok()
        );
        assert_eq!(net.traffic.0.load(Ordering::Relaxed), 1);
        assert_eq!(
            net.block(&endpoint(BYTE, Duration::ZERO), 2, false, &stop, timeout)
                .unwrap_err(),
            "Неполный ответ"
        );
        assert_eq!(
            net.block(&endpoint(BYTE, Duration::ZERO), 0, false, &stop, timeout)
                .unwrap_err(),
            "Лишние данные"
        );
    }

    // Mimic the Cloudflare binary endpoint with a scripted sequence of statuses.
    fn downloads(statuses: &'static [u16]) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        std::thread::spawn(move || {
            for status in statuses {
                let (mut stream, _) = listener.accept().unwrap();
                stream
                    .set_read_timeout(Some(Duration::from_secs(2)))
                    .unwrap();
                let mut line = String::new();
                let mut reader = std::io::BufReader::new(&stream);
                use std::io::BufRead;
                reader.read_line(&mut line).unwrap();
                let count = line
                    .split("bytes=")
                    .nth(1)
                    .unwrap()
                    .split('&')
                    .next()
                    .unwrap()
                    .parse::<usize>()
                    .unwrap();
                loop {
                    line.clear();
                    if reader.read_line(&mut line).unwrap() == 0 || line == "\r\n" {
                        break;
                    }
                }
                let bytes = if *status == 200 { count } else { 0 };
                write!(stream, "HTTP/1.1 {status} fixture\r\nConnection: close\r\nContent-Length: {bytes}\r\n\r\n").unwrap();
                stream.write_all(&vec![0; bytes]).unwrap();
            }
        });
        format!("http://{address}/")
    }

    #[test]
    #[cfg(windows)]
    fn changed_adapter_stops_vpn_only_before_sending() {
        let mut net = fixture_network();
        net.vpn_adapter = Some(0); // not a valid interface
        let flag = Arc::new(AtomicBool::new(false));
        assert_eq!(
            net.block("invalid", 64000, true, &flag, Duration::from_secs(2))
                .unwrap_err(),
            "Остановлено"
        );
        assert!(flag.load(Ordering::Relaxed));
        assert_eq!(net.traffic.1.load(Ordering::Relaxed), 0);
        assert_eq!(net.fresh().vpn_adapter, None);
    }

    #[test]
    fn incomplete_source_tries_reserve_and_resets_the_series() {
        let net = fixture_network();
        let stop = Arc::new(AtomicBool::new(false));
        let samples = Arc::new(std::sync::Mutex::new(Vec::new()));
        let output = samples.clone();
        let emit: Emit = Arc::new(move |event| {
            if event.get("sample").is_some() {
                output.lock().unwrap().push(event["new"] == true);
            }
        });
        let mut test = Test {
            net: &net,
            stop: &stop,
            emit: &emit,
            server: 1,
            fallback: true,
            limited: [false, false, true],
        };
        // A reserve accepts one block and then refuses the next request.
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}/", listener.local_addr().unwrap());
        std::thread::spawn(move || {
            for (status, size) in [(200, 1_048_576), (429, 0)] {
                let (mut stream, _) = listener.accept().unwrap();
                let _ = stream.read(&mut [0; 1024]);
                write!(
                    stream,
                    "HTTP/1.1 {status} test\r\nContent-Length: {size}\r\nConnection: close\r\n\r\n"
                )
                .unwrap();
                stream.write_all(&vec![0; size]).unwrap();
            }
        });
        let primary = downloads(&[200, 200]);
        let rate = test
            .speed_from(false, 3, 6, &[&primary, &base, ""])
            .unwrap()
            .unwrap();
        assert_eq!(rate.server, 0);
        assert_eq!(rate.blocks, 2);
        assert!(rate.reliable());
        assert!(test.limited[1]);
        assert_eq!(net.traffic.0.load(Ordering::Relaxed), 3_000_000 - 1_048_576);
        assert_eq!(*samples.lock().unwrap(), [true, true, false]);
    }

    #[test]
    fn fallback_wraps_to_primary_and_stays_in_budget() {
        let net = fixture_network();
        let stop = Arc::new(AtomicBool::new(false));
        let emit: Emit = Arc::new(|_| {});
        let mut test = Test {
            net: &net,
            stop: &stop,
            emit: &emit,
            server: 2,
            fallback: true,
            limited: [false; NAMES.len()],
        };
        let failed = endpoint(
            b"HTTP/1.1 503 Busy\r\nContent-Length: 0\r\n\r\n",
            Duration::ZERO,
        );
        let primary = downloads(&[200, 200]);
        let rate = test
            .speed_from(false, 2, 3, &[&primary, "", &failed])
            .unwrap()
            .unwrap();
        assert_eq!(rate.server, 0);
        assert_eq!(rate.blocks, 2);
        assert!(rate.reliable());
        assert_eq!(net.traffic.0.load(Ordering::Relaxed), 2_000_000 - 1_048_576);
    }

    #[test]
    fn rate_limit_prevents_more_speed_requests_in_same_job() {
        let net = fixture_network();
        let stop = Arc::new(AtomicBool::new(false));
        let emit: Emit = Arc::new(|_| {});
        let mut test = Test {
            net: &net,
            stop: &stop,
            emit: &emit,
            server: 0,
            fallback: false,
            limited: [false; NAMES.len()],
        };
        let primary = downloads(&[429]);
        assert_eq!(
            test.speed_from(false, 1, 3, &[&primary, "", ""])
                .unwrap_err(),
            "HTTP 429"
        );
        assert!(test.limited[0]);
        assert_eq!(test.latency(5).unwrap_err(), "HTTP 429");
        assert_eq!(
            test.speed_from(true, 1, 4, &["", "", ""]).unwrap_err(),
            "HTTP 429"
        );
        assert_eq!(net.traffic.1.load(Ordering::Relaxed), 0);
    }

    #[test]
    fn interrupted_two_block_warmup_is_retried_once_or_left_unranked() {
        let net = fixture_network();
        let stop = Arc::new(AtomicBool::new(false));
        let emit: Emit = Arc::new(|_| {});
        let mut test = Test {
            net: &net,
            stop: &stop,
            emit: &emit,
            server: 0,
            fallback: false,
            limited: [false; 3],
        };
        let primary = downloads(&[200, 200, 503]);
        let rate = test
            .speed_from(false, 20, 6, &[&primary, "", ""])
            .unwrap()
            .unwrap();
        assert_eq!(rate.blocks, 2);
        assert!(!rate.reliable());

        // A short body models a transport failure after the second block.
        let primary = downloads(&[200, 200, 204, 200, 503]);
        let rate = test
            .speed_from(false, 20, 6, &[&primary, "", ""])
            .unwrap()
            .unwrap();
        assert_eq!(rate.blocks, 3);
        assert!(rate.reliable());
    }

    #[test]
    fn single_warmup_block_is_an_estimate_only() {
        let net = fixture_network();
        let stop = Arc::new(AtomicBool::new(false));
        let emit: Emit = Arc::new(|_| {});
        let mut test = Test {
            net: &net,
            stop: &stop,
            emit: &emit,
            server: 0,
            fallback: false,
            limited: [false; NAMES.len()],
        };
        let primary = downloads(&[200, 503]);
        let sample = test
            .speed_from(false, 1, 3, &[&primary, "", ""])
            .unwrap()
            .unwrap();
        assert_eq!(sample.blocks, 1);
        assert!(!sample.reliable());
        assert_eq!(net.traffic.0.load(Ordering::Relaxed), 64000);
        assert!(
            test.speed_from(true, 0, 0, &["", "", ""])
                .unwrap()
                .is_none()
        );
    }

    #[test]
    fn last_reserve_can_use_remaining_time_but_not_extend_a_phase() {
        let ms = Duration::from_millis;
        assert_eq!(block_timeout(ms(6000), true, true, true), ms(2800));
        assert_eq!(block_timeout(ms(6000), true, false, true), ms(4200));
        assert_eq!(block_timeout(ms(1400), true, false, true), ms(1400));
        assert_eq!(block_timeout(ms(6000), true, false, false), ms(2800));
        assert_eq!(block_timeout(ms(300), true, true, false), ms(300));
    }

    #[test]
    fn short_tail_keeps_chunks_aligned_and_skips_late_uploads() {
        let unit = 1_048_576;
        assert_eq!(tail_size(800_000, 1, 4e6, Duration::from_millis(303)), 0);
        assert_eq!(
            tail_size(2 * unit, unit, 3e6, Duration::from_millis(650)),
            unit
        );
        assert_eq!(tail_size(unit, unit, 1e6, Duration::from_millis(800)), 0);
        assert_eq!(median(&[1., 3., 7., 10.]), 5.);
        assert_eq!(median(&[2., 4., 7.]), 4.);
    }

    #[test]
    fn block_growth_on_a_slow_handshake_is_bounded() {
        assert_eq!(next_size(64000, 0.91, 6000000), 128000);
        assert_eq!(next_size(64000, 0.91, 64000), 64000);
        assert_eq!(next_size(64000, 0.001, 6000000), 6000000);
        assert_eq!(next_size(64000, 1.3, 6000000), 64000);
    }

    #[test]
    fn route_parser_keeps_verified_cloudflare_trace_fields() {
        let trace = "ip=192.0.2.32\nloc=CH\ncolo=ZRH\nwarp=plus\n";
        assert_eq!(
            parse_trace(trace, "Happ".into(), false).unwrap().client,
            "WARP"
        );
        assert!(parse_trace("<html>Unavailable</html>", UNKNOWN.into(), false).is_err());
        assert!(parse_trace("ip=192.0.2.32\nloc=??\ncolo=ZRH\n", UNKNOWN.into(), false).is_err());
    }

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
    fn ip_only_preview_requires_same_location_and_client() {
        let a = Exit {
            client: "Happ".into(),
            ip: "192.0.2.1".into(),
            country: "CH".into(),
            node: "ZRH".into(),
            ..Default::default()
        };
        let mut b = Exit {
            ip: "192.0.2.2".into(),
            ..a.clone()
        };
        assert!(a.switched(&b) && a.ip_only_change(&b));
        b.node = "GVA".into();
        assert!(!a.ip_only_change(&b));
        b.node = a.node.clone();
        b.zapret = true;
        assert!(!a.ip_only_change(&b));
        b.zapret = false;
        b.client = DIRECT.into();
        assert!(!a.ip_only_change(&b));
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
