//! Configuration helpers for environment variable access

use std::env;

/// Get an environment variable, falling back to `default` when it is unset
pub fn get_env_or(key: &str, default: &str) -> String {
    env::var(key).unwrap_or_else(|_| default.to_string())
}
