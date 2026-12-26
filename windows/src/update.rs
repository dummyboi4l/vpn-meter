use base64::{Engine, engine::general_purpose::STANDARD};
use ed25519_dalek::{Signature, VerifyingKey};
use semver::Version;
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::{
    io::{Read, Write},
    time::Duration,
};
const ROOT: &str = "https://github.com/dummyboi4l/vpn-meter/releases";
const KEY: &str = include_str!("../../updates/public.txt");
pub const VERSION: &str = env!("CARGO_PKG_VERSION");
#[derive(Deserialize)]
struct Record {
    version: String,
    size: String,
    sha256: String,
    signature: String,
}
impl Record {
    fn validate(&self, key: &str) -> Option<(Version, u64)> {
        let v = Version::parse(&self.version).ok()?;
        if !v.pre.is_empty() || !v.build.is_empty() {
            return None;
        }
        let n = self.size.parse::<u64>().ok()?;
        if !(1..=128 * 1024 * 1024).contains(&n) {
            return None;
        }
        let pk =
            VerifyingKey::from_bytes(&STANDARD.decode(key.trim()).ok()?.try_into().ok()?).ok()?;
        let sig = Signature::from_slice(&STANDARD.decode(&self.signature).ok()?).ok()?;
        let msg = format!("VPNMeter-v1\nwindows-x64\n{v}\n{n}\n{}", self.sha256);
        pk.verify_strict(msg.as_bytes(), &sig).ok()?;
        Some((v, n))
    }
}
pub fn check(install: bool) -> Result<String, &'static str> {
    let client = reqwest::blocking::Client::builder()
        .https_only(true)
        .user_agent("VPNMeter")
        .timeout(Duration::from_secs(120))
        .build()
        .map_err(|_| "Ошибка HTTPS")?;
    let get = |url: String| {
        client
            .get(url)
            .send()
            .and_then(|x| x.error_for_status())
            .map_err(|_| "GitHub недоступен. Повторите позже.")
    };
    let mut buf = Vec::new();
    get(format!("{ROOT}/latest/download/updates.json"))?
        .take(16384)
        .read_to_end(&mut buf)
        .map_err(|_| "Сбой проверки")?;
    let data: std::collections::HashMap<String, Record> =
        serde_json::from_slice(&buf).map_err(|_| "Неверный формат обновления")?;
    let rec = data.get("windows-x64").ok_or("Нет выпуска Windows")?;
    let (version, n) = rec
        .validate(KEY)
        .ok_or("Подпись обновления недействительна")?;
    if version <= Version::parse(VERSION).unwrap() {
        return Ok("Установлена последняя версия".into());
    }
    if !install {
        return Ok(format!("Доступна версия {version}"));
    }
    let mut file = tempfile::NamedTempFile::new().map_err(|_| "Нет места для обновления")?;
    let mut incoming = get(format!(
        "{ROOT}/download/v{version}/VPN-Meter-Windows-x64.exe"
    ))?
    .take(n + 1);
    let mut hash = Sha256::new();
    let mut bytes = 0;
    let mut chunk = [0u8; 65536];
    loop {
        let size = incoming.read(&mut chunk).map_err(|_| "Неполная загрузка")?;
        if size == 0 {
            break;
        }
        bytes += size as u64;
        hash.update(&chunk[..size]);
        file.write_all(&chunk[..size])
            .map_err(|_| "Ошибка записи")?;
    }
    if bytes != n || format!("{:x}", hash.finalize()) != rec.sha256 {
        return Err("Файл обновления повреждён");
    }
    #[cfg(windows)]
    self_replace::self_replace(file.path())
        .map_err(|_| "Не удалось обновить файл. Проверьте права на папку.")?;
    Ok(format!("Версия {version} готова. Перезапустите VPN Meter."))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn signature_binds_platform_size_version() {
        use ed25519_dalek::{Signer, SigningKey};
        let sk = SigningKey::from_bytes(&[51; 32]);
        let pk = STANDARD.encode(sk.verifying_key().as_bytes());
        let mut r = Record {
            version: "3.0.1".into(),
            size: "123".into(),
            sha256: "test".into(),
            signature: STANDARD.encode(
                sk.sign(b"VPNMeter-v1\nwindows-x64\n3.0.1\n123\ntest")
                    .to_bytes(),
            ),
        };
        assert!(r.validate(&pk).is_some());
        assert!(r.validate(KEY).is_none());
        r.size = "124".into();
        assert!(r.validate(&pk).is_none());
        r.size = "123".into();
        r.version = "3.0.2".into();
        assert!(r.validate(&pk).is_none());
    }
}
