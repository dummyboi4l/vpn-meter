#![cfg_attr(all(windows, not(debug_assertions)), windows_subsystem = "windows")]
mod clients;
#[cfg(all(feature = "diagnostics", any(windows, test)))]
mod diagnostics;
mod net;
#[cfg(windows)]
mod platform;
#[cfg(windows)]
mod resolver;
mod update;
#[cfg(any(windows, test))]
mod window_size;
#[cfg(not(windows))]
mod platform {
    pub fn detect() -> (String, bool) {
        (crate::net::UNKNOWN.into(), false)
    }
}
use net::*;
use serde_json::{Value, json};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    thread,
    time::{Duration, Instant},
};

fn measurement_route(
    network: &Network,
    stop: &Stop,
    emit: &Emit,
    phase: &'static str,
) -> (Option<Exit>, bool) {
    #[cfg(all(windows, feature = "diagnostics"))]
    let started = Instant::now();
    let (route, attempts) = network.measurement_route(stop);
    #[cfg(all(windows, feature = "diagnostics"))]
    emit(
        json!({"routeProbe":phase,"timing":network.timing(),"outcome":route.as_ref().err().map_or("ok", |e| e.as_str()),
        "ms":started.elapsed().as_millis(),"attempts":attempts}),
    );
    #[cfg(not(all(windows, feature = "diagnostics")))]
    let _ = (emit, phase, attempts);
    let limited = route.as_ref().is_err_and(|e| e == "HTTP 429");
    (route.ok(), limited)
}

fn measure(network: &Network, request: &Value, stop: &Stop, emit: &Emit) -> Result<Value> {
    let mode = request["mode"].as_str().unwrap_or("Полный");
    let (count, down, up, ds, us) = plan(mode);
    cancel(stop)?;
    emit(json!({"stage":"Проверка маршрута","progress":0.05}));
    let (start, trace_limited) = measurement_route(network, stop, emit, "start");
    cancel(stop)?;
    let (name, zapret) = start
        .as_ref()
        .map(|r| (r.client.clone(), r.zapret))
        .unwrap_or_else(platform::detect);
    #[cfg(all(windows, feature = "diagnostics"))]
    emit(json!({"jobClient":name,"tunnel":platform::happ_tunnel()}));
    if request["vpnOnly"] == true && !VPN.contains(&name.as_str()) {
        return Ok(json!({"skip":true,"route":start}));
    }
    if let Some(r) = &start {
        emit(json!({"runningRoute":r}))
    }
    // A 429 on the initial trace applies to the same host as the speed
    // endpoint. Do not keep sending requests to it during this job.
    let mut test = Test {
        net: network,
        stop,
        emit,
        server: 0,
        limited: [trace_limited, false, false],
        fallback: request["fallback"] != false,
    };
    let mut warnings = Vec::new();
    let latency = match test.latency(count) {
        Ok(pair) => Some(pair),
        Err(e) if down == 0 && up == 0 => return Err(test_failure(&e)),
        Err(e) => {
            cancel(stop)?;
            warnings.push(format!("Задержка · {}", test_failure(&e)));
            None
        }
    };
    let latency_source = latency.map(|_| NAMES[test.server]);
    let (ping, jitter) = latency.unzip();
    emit(json!({"ping":ping,"jitter":jitter,"clearLatency":latency.is_none()}));
    let download = test.speed(false, down, ds).unwrap_or_else(|e| {
        warnings.push(format!("Загрузка · {}", test_failure(&e)));
        None
    });
    cancel(stop)?;
    let down_rate = download.as_ref().map(|r| r.mb_per_sec);
    emit(json!({"down":down_rate}));
    let upload = test.speed(true, up, us).unwrap_or_else(|e| {
        warnings.push(format!("Отдача · {}", test_failure(&e)));
        None
    });
    cancel(stop)?;
    if latency.is_none() && download.is_none() && upload.is_none() {
        return Err(warnings.join(" · "));
    }
    let up_rate = upload.as_ref().map(|r| r.mb_per_sec);
    let source = download
        .as_ref()
        .or(upload.as_ref())
        .map(|r| NAMES[r.server])
        .or(latency_source);
    let too_few = [download.as_ref(), upload.as_ref()]
        .into_iter()
        .flatten()
        .any(|r| !r.reliable());
    if too_few {
        warnings.push("Мало данных для оценки скорости. Вне рейтинга.".into());
    }
    emit(json!({"up":up_rate,"stage":"Проверка маршрута","progress":0.96}));
    let end = if test.limited[0] {
        warnings.push(test_failure("HTTP 429"));
        None
    } else {
        measurement_route(&network.fresh(), stop, emit, "finish").0
    };
    cancel(stop)?;
    let mut verified = false;
    let mut rotated = false;
    if let (Some(a), Some(b)) = (&start, &end) {
        if a.switched(b) {
            #[cfg(all(windows, feature = "diagnostics"))]
            emit(
                json!({"routeDifference":true,"ip_changed":a.ip!=b.ip,"country_changed":a.country!=b.country,
                "client_changed":a.client!=b.client,"warp_changed":a.warp!=b.warp,"zapret_changed":a.zapret!=b.zapret}),
            );
            let preview = a.ip_only_change(b).then(|| {
                json!({
                    "mode":mode,"ping":ping,"jitter":jitter,"down":down_rate,"up":up_rate,
                    "client":b.client, "zapret":b.zapret, "source":source,
                    "latencySource":latency_source,
                    "downloadSource":download.as_ref().map(|r| NAMES[r.server]),
                    "uploadSource":upload.as_ref().map(|r| NAMES[r.server]),
                    "downloadBlocks":download.as_ref().map(|r| r.blocks),
                    "uploadBlocks":upload.as_ref().map(|r| r.blocks)
                })
            });
            return Ok(json!({"changed":true,"route":b,"preview":preview}));
        }
        verified = true;
        rotated = a.ip != b.ip;
    }
    let route_warning = match (start.is_none(), end.is_none()) {
        (true, true) => Some("Маршрут не подтверждён до и после замера"),
        (true, false) => Some("Маршрут не подтверждён до замера"),
        (false, true) => Some("Маршрут не подтверждён после замера"),
        (false, false) => None,
    };
    if let Some(reason) = route_warning {
        warnings.push(format!("{reason}. Вне рейтинга."));
    }
    let route = end.or(start).unwrap_or(Exit {
        client: name,
        zapret,
        ..Default::default()
    });
    let complete = !too_few
        && latency.is_some()
        && (down == 0 || download.is_some())
        && (up == 0 || upload.is_some());
    let note = route_warning.or_else(|| {
        if latency.is_none() {
            Some("Не удалось замерить задержку")
        } else if too_few {
            Some("Мало данных для оценки скорости")
        } else if !complete {
            Some("Скорость измерена не полностью")
        } else {
            None
        }
    });
    Ok(json!({
        "route":route,
        "reading":{"mode":mode,"date":chrono::Local::now().timestamp_millis(),"ping":ping,
            "jitter":jitter,"down":down_rate,"up":up_rate,"source":source,
            "latencySource":latency_source,"downloadSource":download.as_ref().map(|r| NAMES[r.server]),
            "uploadSource":upload.as_ref().map(|r| NAMES[r.server]),
            "downloadBlocks":download.as_ref().map(|r| r.blocks),"uploadBlocks":upload.as_ref().map(|r| r.blocks),
            "rotated":rotated,"verified":verified,"complete":complete,"country":route.country,
            "node":route.node,"client":route.client,"zapret":route.zapret,"note":note},
        "error":warnings.join(" · ")
    }))
}

fn test_failure(error: &str) -> String {
    match error {
        "Вместо файла получен HTML" => {
            "Узел вернул веб-страницу вместо данных теста".into()
        }
        "HTTP 429" => "Сервер ограничил частоту запросов. Повтори позже".into(),
        "Тайм-аут" => "Узел не ответил вовремя".into(),
        _ => error.to_owned(),
    }
}

fn job(net: Network, v: Value, stop: Stop, emit: Emit) {
    thread::spawn(move || {
        let net = net.fresh();
        let result = match v["cmd"].as_str().unwrap_or("") {
            "test" => {
                #[cfg(windows)]
                let net = {
                    let mut job_net = net;
                    if v["vpnOnly"] == true {
                        job_net.vpn_adapter = Some(platform::adapter_index().unwrap_or(0));
                    }
                    job_net
                };
                measure(&net, &v, &stop, &emit)
            }
            "stability" => {
                let duration = Duration::from_secs(match v["minutes"].as_u64() {
                    Some(1) => 60,
                    Some(15) => 900,
                    _ => 300,
                });
                let start = Instant::now();
                while !stop.load(Ordering::Relaxed) && start.elapsed() < duration {
                    let t = Instant::now();
                    let sample = net.ping(0, &stop, Duration::from_secs(3)).ok();
                    if stop.load(Ordering::Relaxed) {
                        break;
                    }
                    emit(json!({"stability":sample}));
                    while t.elapsed() < Duration::from_secs(5) && !stop.load(Ordering::Relaxed) {
                        thread::sleep(Duration::from_millis(100))
                    }
                }
                Ok(json!({"diagnosed":true}))
            }
            "sites" => {
                thread::scope(|scope| {
                    if let Some(hosts) = v["hosts"].as_array() {
                        for host in hosts.iter().take(16).filter_map(Value::as_str) {
                            let emit = &emit;
                            let net = &net;
                            let stop = &stop;
                            scope.spawn(move || {
                                let reply = net.site(host, stop);
                                if !stop.load(Ordering::Relaxed) {
                                    emit(json!({"site":host,"reply":reply}));
                                }
                            });
                        }
                    }
                });
                Ok(json!({"diagnosed":true}))
            }
            _ => Err("Ошибка команды".into()),
        };
        let mut event = if stop.load(Ordering::Relaxed) {
            json!({"cancelled":true})
        } else {
            result.unwrap_or_else(|err| json!({"error":err}))
        };
        event["finished"] = json!(true);
        emit(event);
    });
}
#[cfg(windows)]
fn main() {
    platform::launch()
}
#[cfg(not(windows))]
fn main() {
    println!("The GUI targets Windows x64. Use cargo test on this platform.")
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn cancelled() {
        let flag = Arc::new(AtomicBool::new(true));
        assert!(cancel(&flag).is_err())
    }
}
