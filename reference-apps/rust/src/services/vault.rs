//! HashiCorp Vault integration for secrets management

use crate::config::get_env_or;

/// Read the KV v2 secret stored for `service` (e.g. "postgres", "redis-1")
pub async fn get_vault_secret(service: &str) -> Result<serde_json::Value, String> {
    let vault_addr = get_env_or("VAULT_ADDR", "http://vault:8200");
    let vault_token = get_env_or("VAULT_TOKEN", "");

    let url = format!("{}/v1/secret/data/{}", vault_addr, service);

    let client = reqwest::Client::new();
    let response = client
        .get(&url)
        .header("X-Vault-Token", vault_token)
        .send()
        .await
        .map_err(|e| format!("Vault request failed: {}", e))?;

    if !response.status().is_success() {
        return Err(format!("Vault returned status: {}", response.status()));
    }

    let data: serde_json::Value = response
        .json()
        .await
        .map_err(|e| format!("Failed to parse Vault response: {}", e))?;

    Ok(data["data"]["data"].clone())
}
