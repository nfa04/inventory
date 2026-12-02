// SPDX-License-Identifier: AGPL-3.0-or-later
use home_inventory_server::{AppState, config::Config, db, router};
use tracing_subscriber::EnvFilter;

/// glibc raises its mmap threshold dynamically (up to 32 MiB) after freeing a
/// big block, so later multi-MiB buffers (Argon2's 19 MiB) come from the heap
/// and are never returned: a login burst left the process ~60 MiB heavier
/// forever. Pinning the threshold keeps big buffers mmap'ed, so they go back to
/// the OS on free. (Same as MALLOC_MMAP_THRESHOLD_=262144 in the environment.)
#[cfg(all(target_os = "linux", target_env = "gnu"))]
fn tune_malloc() {
    // SAFETY: mallopt only sets allocator tunables; called once before any threads exist.
    unsafe {
        libc::mallopt(libc::M_MMAP_THRESHOLD, 256 * 1024);
        libc::mallopt(libc::M_TRIM_THRESHOLD, 1024 * 1024);
    }
}

#[cfg(not(all(target_os = "linux", target_env = "gnu")))]
fn tune_malloc() {}

/// `home-inventory-server healthcheck`: plain HTTP GET of /healthz on the
/// configured `BIND` port, for the container HEALTHCHECK (the distroless image
/// has no shell, curl or wget). Exit code 0 only on a 200 response.
fn healthcheck() -> std::process::ExitCode {
    use std::io::{Read, Write};
    use std::net::{Ipv4Addr, SocketAddr, TcpStream};
    use std::time::Duration;

    let timeout = Duration::from_secs(2);
    let bind = std::env::var("BIND").unwrap_or_else(|_| "0.0.0.0:8080".into());
    // Only the port matters; always probe the loopback interface.
    let port = bind
        .rsplit_once(':')
        .and_then(|(_, p)| p.parse::<u16>().ok())
        .unwrap_or(8080);
    let addr = SocketAddr::from((Ipv4Addr::LOCALHOST, port));
    let probe = || -> std::io::Result<bool> {
        let mut stream = TcpStream::connect_timeout(&addr, timeout)?;
        stream.set_read_timeout(Some(timeout))?;
        stream.set_write_timeout(Some(timeout))?;
        stream.write_all(
            format!("GET /healthz HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n\r\n")
                .as_bytes(),
        )?;
        let mut buf = [0u8; 64];
        let mut len = 0;
        // The status line is all we need; read until we have it.
        while len < buf.len() && !buf[..len].contains(&b'\n') {
            match stream.read(&mut buf[len..])? {
                0 => break,
                n => len += n,
            }
        }
        let head = String::from_utf8_lossy(&buf[..len]);
        Ok(head.split_whitespace().nth(1) == Some("200"))
    };
    match probe() {
        Ok(true) => std::process::ExitCode::SUCCESS,
        _ => std::process::ExitCode::FAILURE,
    }
}

fn main() -> anyhow::Result<std::process::ExitCode> {
    if std::env::args().nth(1).as_deref() == Some("healthcheck") {
        return Ok(healthcheck());
    }
    tune_malloc();
    // Two worker threads are plenty and keep memory low.
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        // Argon2 (max 2 at once) and static-file reads; bounds thread stacks and malloc arenas.
        .max_blocking_threads(4)
        .enable_all()
        .build()?
        .block_on(run())?;
    Ok(std::process::ExitCode::SUCCESS)
}

async fn run() -> anyhow::Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(EnvFilter::try_from_default_env().unwrap_or_else(|_| "info".into()))
        .init();
    let config = Config::from_env()?;
    let pool = db::connect(&config.database_url).await?;
    sqlx::migrate!().run(&pool).await?;
    db::bootstrap_admin(&pool, &config).await?;

    let bind = config.bind.clone();
    let app = router(AppState::new(pool, config)?);
    let listener = tokio::net::TcpListener::bind(&bind).await?;
    tracing::info!(%bind, "listening");
    axum::serve(listener, app)
        .with_graceful_shutdown(shutdown_signal())
        .await?;
    Ok(())
}

/// Resolves on ctrl-c or SIGTERM (what docker/systemd send on stop).
async fn shutdown_signal() {
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };
    #[cfg(unix)]
    let terminate = async {
        match tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate()) {
            Ok(mut sig) => {
                sig.recv().await;
            }
            Err(_) => std::future::pending::<()>().await,
        }
    };
    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();
    tokio::select! { _ = ctrl_c => {}, _ = terminate => {} }
    tracing::info!("shutting down");
}
