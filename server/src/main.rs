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

fn main() -> anyhow::Result<()> {
    tune_malloc();
    // Two worker threads are plenty and keep memory low.
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        // Argon2 (max 2 at once) and static-file reads; bounds thread stacks and malloc arenas.
        .max_blocking_threads(4)
        .enable_all()
        .build()?
        .block_on(run())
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
