#![cfg_attr(all(windows, not(debug_assertions)), windows_subsystem = "windows")]
mod clients;
mod net;
#[cfg(windows)]
mod platform;
mod update;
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

fn measure(network: &Network, request: &Value, stop: &Stop, emit: &Emit) -> Result<Value> {
    let mode = request["mode"].as_str().unwrap_or("Полный");
    let (count, down, up, ds, us) = plan(mode);
    let start = network.route().ok();
    cancel(stop)?;
    let (name, zapret) = start
        .as_ref()
        .map(|r| (r.client.clone(), r.zapret))
        .unwrap_or_else(platform::detect);
    if request["vpnOnly"] == true && !VPN.contains(&name.as_str()) {
        return Ok(json!({"skip":true,"route":start}));
    }
    if let Some(r) = &start {
        emit(json!({"runningRoute":r}))
    }
    let mut test = Test {
        net: network,
        stop,
        emit,
        server: 0,
        fallback: request["fallback"] != false,
    };
    let (ping, jitter) = test.latency(count)?;
    emit(json!({"ping":ping,"jitter":jitter}));
    let mut errors = vec![];
    let download = test.speed(false, down, ds).unwrap_or_else(|e| {
        errors.push(format!("Загрузка · {e}"));
        None
    });
    cancel(stop)?;
    emit(json!({"down":download}));
    let upload = test.speed(true, up, us).unwrap_or_else(|e| {
        errors.push(format!("Отдача · {e}"));
        None
    });
    cancel(stop)?;
    emit(json!({"up":upload,"stage":"Проверка IP","progress":0.96}));
    let end = network.route().ok();
    cancel(stop)?;
    let mut verified = false;
    let mut rotated = false;
    if let (Some(a), Some(b)) = (&start, &end) {
        if a.switched(b) {
            return Ok(json!({"changed":true,"route":b}));
        }
        verified = true;
        rotated = a.ip != b.ip;
    } else {
        errors.push("IP не подтверждён. Вне рейтинга.".into())
    }
    let route = end.or(start).unwrap_or(Exit {
        client: name,
        zapret,
        ..Default::default()
    });
    Ok(
        json!({"route":route,"reading":{"mode":mode,"date":chrono::Local::now().timestamp_millis(),"ping":ping,"jitter":jitter,"down":download,"up":upload,"source":NAMES[test.server],"rotated":rotated,"verified":verified,"complete":(down==0||download.is_some())&&(up==0||upload.is_some()),"country":route.country,"node":route.node,"client":route.client,"zapret":route.zapret},"error":errors.join(" · ")}),
    )
}

fn job(net: Network, v: Value, stop: Stop, emit: Emit) {
    thread::spawn(move || {
        let net = Network {
            traffic: net.traffic.clone(),
            ..Network::new()
        };
        let result = match v["cmd"].as_str().unwrap_or("") {
            "test" => measure(&net, &v, &stop, &emit),
            "stability" => {
                let duration = Duration::from_secs(match v["minutes"].as_u64() {
                    Some(1) => 60,
                    Some(15) => 900,
                    _ => 300,
                });
                let start = Instant::now();
                while !stop.load(Ordering::Relaxed) && start.elapsed() < duration {
                    let t = Instant::now();
                    let sample = net.ping(0, &stop).ok();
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
                                let reply = net.site(host);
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
