// SPDX-License-Identifier: AGPL-3.0-or-later
//! Runtime configuration, read once from environment variables.

use std::path::PathBuf;

#[derive(Debug, Clone)]
pub struct Config {
    pub database_url: String,
    pub bind: String,
    pub web_dir: PathBuf,
    pub off_enabled: bool,
    /// Base URL of Open Food Facts. Configurable so tests can point it at a stub.
    pub off_base_url: String,
    pub admin_bootstrap_user: Option<String>,
    pub admin_bootstrap_password: Option<String>,
    pub household_name: String,
    pub source_url: String,
}

fn env_opt(key: &str) -> Option<String> {
    std::env::var(key).ok().filter(|v| !v.is_empty())
}

impl Config {
    pub fn from_env() -> anyhow::Result<Self> {
        let database_url = env_opt("DATABASE_URL")
            .ok_or_else(|| anyhow::anyhow!("DATABASE_URL is required"))?;
        Ok(Self {
            database_url,
            bind: env_opt("BIND").unwrap_or_else(|| "0.0.0.0:8080".into()),
            web_dir: env_opt("WEB_DIR").unwrap_or_else(|| "./web".into()).into(),
            off_enabled: env_opt("OFF_ENABLED")
                .map(|v| !matches!(v.to_ascii_lowercase().as_str(), "false" | "0" | "no"))
                .unwrap_or(true),
            off_base_url: env_opt("OFF_BASE_URL")
                .unwrap_or_else(|| "https://world.openfoodfacts.org".into()),
            admin_bootstrap_user: env_opt("ADMIN_BOOTSTRAP_USER"),
            admin_bootstrap_password: env_opt("ADMIN_BOOTSTRAP_PASSWORD"),
            household_name: env_opt("HOUSEHOLD_NAME").unwrap_or_else(|| "Home".into()),
            source_url: env_opt("SOURCE_URL").unwrap_or_default(),
        })
    }
}
