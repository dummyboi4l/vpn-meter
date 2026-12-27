//! Some Happ TUN installations return A immediately but never answer AAAA.
//! Leave proxy selection to reqwest. Only resolve a host when its connector
//! actually asks, using Winsock, never a separate DNS server or a fixed IP.
use reqwest::dns::{Addrs, Name, Resolve, Resolving};
use std::net::{SocketAddr, ToSocketAddrs};
use windows_sys::Win32::Networking::WinSock::*;

pub(crate) struct TunnelDns {
    #[cfg(feature = "diagnostics")]
    pub(crate) dns: std::sync::Arc<std::sync::atomic::AtomicU64>,
}

fn measurement_host(host: &str) -> bool {
    matches!(
        host,
        "speed.cloudflare.com" | "fra.speedtest.clouvider.net" | "ams.speedtest.clouvider.net"
    )
}

impl Resolve for TunnelDns {
    fn resolve(&self, name: Name) -> Resolving {
        #[cfg(feature = "diagnostics")]
        let dns = self.dns.clone();
        Box::pin(async move {
            #[cfg(feature = "diagnostics")]
            let started = std::time::Instant::now();
            #[cfg(feature = "diagnostics")]
            dns.store(u64::MAX, std::sync::atomic::Ordering::Relaxed);
            let addresses = tokio::task::spawn_blocking(move || {
                let host = name.as_str();
                if measurement_host(host) {
                    let addresses = ipv4(host);
                    if !addresses.is_empty() {
                        return Ok(addresses);
                    }
                }
                // Preserve the usual dual-stack lookup for proxy endpoints,
                // website checks and networks without A records.
                (host, 0).to_socket_addrs().map(Iterator::collect::<Vec<_>>)
            })
            .await?;
            #[cfg(feature = "diagnostics")]
            dns.store(
                started.elapsed().as_millis() as u64 + 1,
                std::sync::atomic::Ordering::Relaxed,
            );
            let addresses = addresses?;
            Ok(Box::new(addresses.into_iter()) as Addrs)
        })
    }
}

fn ipv4(host: &str) -> Vec<SocketAddr> {
    let name: Vec<_> = host.encode_utf16().chain(Some(0)).collect();
    let hints = ADDRINFOW {
        ai_family: AF_INET as i32,
        ai_socktype: SOCK_STREAM,
        ..Default::default()
    };
    let mut list = std::ptr::null_mut();
    let mut result = Vec::new();
    // SAFETY: the wide name and hints outlive the synchronous call. Only
    // copy addresses of the requested family and release Winsock's list once.
    unsafe {
        if WSAStartup(0x0202, &mut WSADATA::default()) != 0 {
            return result;
        }
        if GetAddrInfoW(name.as_ptr(), std::ptr::null(), &hints, &mut list) == 0 && !list.is_null()
        {
            let mut ptr = list;
            while let Some(row) = ptr.as_ref() {
                if row.ai_family == AF_INET as i32
                    && row.ai_addrlen >= size_of::<SOCKADDR_IN>()
                    && !row.ai_addr.is_null()
                {
                    let addr = &*row.ai_addr.cast::<SOCKADDR_IN>();
                    result.push(SocketAddr::from((
                        addr.sin_addr.S_un.S_addr.to_ne_bytes(),
                        0,
                    )));
                }
                ptr = row.ai_next;
            }
            FreeAddrInfoW(list);
        }
        WSACleanup();
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn lookup_is_scoped_and_uses_network_byte_order() {
        assert!(measurement_host("fra.speedtest.clouvider.net"));
        assert!(!measurement_host("speed.cloudflare.com.example"));
        assert!(!measurement_host("localhost"));
        let v = ipv4("127.0.0.1");
        assert!(!v.is_empty());
        assert!(v.iter().all(|x| x.ip().is_loopback() && x.port() == 0));
    }
}
