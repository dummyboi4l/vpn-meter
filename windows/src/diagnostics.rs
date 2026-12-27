use crate::{Value, json};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, Seek, SeekFrom, Write},
    path::{Path, PathBuf},
};

const MAX_BYTES: u64 = 256 * 1024;

pub(crate) struct Journal {
    path: PathBuf,
    file: Option<File>,
    bytes: u64,
}

impl Journal {
    pub(crate) fn new(dir: &Path) -> Self {
        let path = dir.join("diagnostics.jsonl");
        let file = OpenOptions::new()
            .create(true)
            // Windows append-only handles cannot truncate a full journal.
            .write(true)
            .truncate(false)
            .open(&path)
            .and_then(|mut file| {
                file.seek(SeekFrom::End(0))?;
                Ok(file)
            })
            .ok();
        let bytes = file
            .as_ref()
            .and_then(|f| f.metadata().ok())
            .map_or(0, |m| m.len());
        Self { path, file, bytes }
    }

    pub(crate) fn record(&mut self, event: &str, data: Value) {
        let Some(file) = &mut self.file else { return };
        let entry = json!({ "at": chrono::Utc::now().to_rfc3339(), "event": event, "data": data });
        let Ok(mut row) = serde_json::to_vec(&entry) else {
            return;
        };
        row.push(b'\n');
        if row.len() as u64 > MAX_BYTES {
            return;
        }
        if self.bytes + row.len() as u64 > MAX_BYTES {
            if file.rewind().and_then(|_| file.set_len(0)).is_err() {
                return;
            }
            self.bytes = 0;
        }
        if file.write_all(&row).is_ok() {
            self.bytes += row.len() as u64;
        }
    }

    pub(crate) fn export(&self, destination: &Path) -> io::Result<()> {
        if self.path == destination {
            return Ok(());
        }
        // Read the complete snapshot before writing, including when paths alias.
        fs::write(destination, fs::read(&self.path)?)
    }
}

pub(crate) fn provider(value: &Value) -> &str {
    value
        .as_str()
        .filter(|s| crate::net::VPN.contains(s) || *s == crate::net::DIRECT)
        .unwrap_or("unknown")
}

pub(crate) fn outcome(value: &Value) -> Value {
    let reason = match value.as_str() {
        Some("ok") => "ok",
        Some("Тайм-аут") => "timeout",
        Some("Лимит этапа") => "phase_deadline",
        Some("Ошибка сети") => "network_error",
        Some("Сбой проверки сети" | "Неполный ответ") => {
            "incomplete_response"
        }
        Some("Маршрут не подтверждён") => "invalid_route",
        Some("Вместо файла получен HTML") => "unexpected_html",
        Some("Лишние данные") => "unexpected_length",
        Some("Обрыв соединения") => "connection_lost",
        Some("Остановлено") => "cancelled",
        _ => "unavailable",
    };
    let status = value
        .as_str()
        .and_then(|v| v.strip_prefix("HTTP "))
        .and_then(|v| v.parse::<u16>().ok())
        .filter(|code| (100..600).contains(code));
    if let Some(status) = status {
        json!({"reason":"http","status":status})
    } else {
        json!({"reason":reason})
    }
}

pub(crate) fn result(result: &Value) -> Value {
    // Only the same allowlisted metrics, never the route itself. Keep the
    // distinction between a transient preview and a history entry.
    let preview = result["preview"].is_object();
    let reading = if preview {
        &result["preview"]
    } else {
        &result["reading"]
    };
    json!({
        "cancelled": result["cancelled"] == true, "route_changed": result["changed"] == true,
        "preview_only": preview,
        "skipped": result["skip"] == true, "has_result": !preview && reading.is_object(),
        "verified": !preview && reading["verified"] == true, "complete": !preview && reading["complete"] == true,
        "client": provider(&reading["client"]), "zapret": reading["zapret"] == true,
        "server": reading["source"].as_str().filter(|s| crate::net::NAMES.contains(s)),
        "latency_server": reading["latencySource"].as_str().filter(|s| crate::net::NAMES.contains(s)),
        "download_server": reading["downloadSource"].as_str().filter(|s| crate::net::NAMES.contains(s)),
        "upload_server": reading["uploadSource"].as_str().filter(|s| crate::net::NAMES.contains(s)),
        "download_blocks": reading["downloadBlocks"].as_u64(), "upload_blocks": reading["uploadBlocks"].as_u64(),
        "download_mb_s": reading["down"].as_f64(), "upload_mb_s": reading["up"].as_f64(),
        "latency_ms": reading["ping"].as_f64(), "jitter_ms": reading["jitter"].as_f64(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reopens_appends_and_rewinds_after_multiple_rotations() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("diagnostics.jsonl");
        Journal::new(dir.path()).record("first", json!({}));
        let mut journal = Journal::new(dir.path());
        journal.record("second", json!({}));
        let before = fs::read_to_string(&path).unwrap();
        assert_eq!(before.lines().count(), 2);
        assert!(before.contains("first"));
        journal.record("oversized", json!({"x":"a".repeat(MAX_BYTES as usize)}));
        assert_eq!(fs::read_to_string(&path).unwrap(), before);
        for n in 0..4 {
            journal.record("large", json!({"x":"x".repeat(150_000)}));
            journal.record("last", json!({"n":n}));
            let text = fs::read_to_string(&path).unwrap();
            assert!(text.len() as u64 <= MAX_BYTES);
            let rows: Vec<Value> = text
                .lines()
                .map(|line| serde_json::from_str(line).unwrap())
                .collect();
            assert_eq!(rows.last().unwrap()["data"]["n"], n);
            if n > 0 {
                assert_eq!(rows.len(), 2);
            }
        }
    }

    #[test]
    fn preview_is_diagnosable_but_never_verified_or_identifying() {
        let value = result(&json!({"changed":true, "route":{"ip":"192.0.2.1"},
            "preview":{"verified":true,"complete":true,"client":"Happ","down":2.5,
            "downloadBlocks":5,"source":"private.example","ip":"192.0.2.2"}}));
        assert_eq!(value["preview_only"], true);
        assert_eq!(value["has_result"], false);
        assert_eq!(value["verified"], false);
        assert_eq!(value["complete"], false);
        assert_eq!(value["download_mb_s"], 2.5);
        assert_eq!(value["download_blocks"], 5);
        assert_eq!(value["client"], "Happ");
        assert!(!value.to_string().contains("192.0.2"));
        assert!(!value.to_string().contains("private.example"));
    }

    #[test]
    fn result_exports_only_allowed_fields() {
        let sample = json!({"route":{"ip":"203.0.113.16"},"error":"private.example",
            "reading":{"client":"a private profile","source":"secret.example","downloadSource":"secret.example","uploadSource":"private","latencySource":"secret","ping":13.0},
            "config":"private-key","login":"my-user"});
        let output = result(&sample);
        assert_eq!(output["client"], "unknown");
        assert_eq!(output["latency_ms"], 13.0);
        let text = output.to_string();
        for secret in ["203.0.113.16", "private", "secret", "my-user"] {
            assert!(!text.contains(secret));
        }
    }

    #[test]
    fn export_stays_bounded_and_uses_valid_json_lines() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("diagnostics.jsonl");
        fs::write(&path, vec![b' '; MAX_BYTES as usize - 2]).unwrap();
        let mut journal = Journal::new(dir.path());
        journal.record("start", json!({"version":"test"}));
        journal.record("end", json!({}));
        let copy = dir.path().join("export.jsonl");
        journal.export(&copy).unwrap();
        let log = fs::read_to_string(copy).unwrap();
        assert_eq!(log.lines().count(), 2);
        for line in log.lines() {
            assert!(serde_json::from_str::<Value>(line).is_ok())
        }
    }
}
