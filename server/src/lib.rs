// SPDX-License-Identifier: AGPL-3.0-or-later
//! Home inventory server: REST + offline-first sync API for a household's food stock.

pub mod auth;
pub mod config;
pub mod db;
pub mod error;
pub mod off;
pub mod routes;
pub mod sync;
pub mod wire;

use std::sync::Arc;

use axum::{
    Router,
    extract::{DefaultBodyLimit, FromRequest, FromRequestParts},
    routing::{any, get, patch, post},
};
use sqlx::PgPool;
use tower_http::{
    compression::CompressionLayer,
    services::{ServeDir, ServeFile},
    trace::TraceLayer,
};

use crate::{config::Config, error::AppError, off::Off};

/// Shared state handed to every handler. Cloning is cheap (Arc / pool handle).
#[derive(Clone)]
pub struct AppState {
    pub pool: PgPool,
    pub config: Arc<Config>,
    pub off: Arc<Off>,
}

impl AppState {
    pub fn new(pool: PgPool, config: Config) -> anyhow::Result<Self> {
        let off = Off::new(&config.off_base_url, config.off_enabled)?;
        Ok(Self {
            pool,
            config: Arc::new(config),
            off: Arc::new(off),
        })
    }
}

/// `Json` that reports bad bodies in the contract's error format.
#[derive(FromRequest)]
#[from_request(via(axum::Json), rejection(AppError))]
pub struct ApiJson<T>(pub T);

/// `Query` that reports bad parameters in the contract's error format.
#[derive(FromRequestParts)]
#[from_request(via(axum::extract::Query), rejection(AppError))]
pub struct ApiQuery<T>(pub T);

/// Build the full application router (API plus optional static web files).
pub fn router(state: AppState) -> Router {
    let web_dir = state.config.web_dir.clone();

    let mut app = Router::new()
        .route("/healthz", get(|| async { "ok" }))
        .route("/api/about", get(routes::about::about))
        .route("/api/auth/login", post(routes::auth::login))
        .route("/api/auth/logout", post(routes::auth::logout))
        .route("/api/me", get(routes::auth::me))
        .route(
            "/api/users",
            get(routes::users::list).post(routes::users::create),
        )
        .route("/api/users/{id}", patch(routes::users::update))
        .route(
            "/api/products/lookup/{barcode}",
            get(routes::products::lookup),
        )
        // 1000 ops of ~400 B is well under 1 MiB; 4 MiB leaves ample headroom.
        .route(
            "/api/sync/push",
            post(routes::sync::push).layer(DefaultBodyLimit::max(4 * 1024 * 1024)),
        )
        .route("/api/sync/pull", get(routes::sync::pull))
        // Unknown /api paths get a JSON 404 instead of the web app's index.html.
        .route("/api/{*rest}", any(|| async { AppError::NotFound }));

    if web_dir.is_dir() {
        // Single-page app: unknown paths fall back to index.html.
        let index = ServeFile::new(web_dir.join("index.html"));
        app = app.fallback_service(ServeDir::new(&web_dir).fallback(index));
    } else {
        tracing::warn!(dir = %web_dir.display(), "WEB_DIR not found; serving the API only");
    }

    app.layer(CompressionLayer::new())
        .layer(TraceLayer::new_for_http())
        .with_state(state)
}
