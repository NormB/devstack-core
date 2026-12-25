//! Request and response types shared by the route handlers

use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize)]
pub struct ApiInfo {
    pub name: String,
    pub version: String,
    pub language: String,
    pub framework: String,
    pub description: String,
    pub docs: String,
    pub health: String,
    pub metrics: String,
    pub redis_cluster: RedisClusterEndpoints,
    pub examples: ExampleEndpoints,
    pub note: String,
}

#[derive(Serialize, Deserialize)]
pub struct RedisClusterEndpoints {
    pub nodes: String,
    pub slots: String,
    pub info: String,
    pub node_info: String,
}

#[derive(Serialize, Deserialize)]
pub struct ExampleEndpoints {
    pub vault: String,
    pub databases: String,
    pub cache: String,
    pub messaging: String,
}

#[derive(Serialize, Deserialize)]
pub struct HealthResponse {
    pub status: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub timestamp: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub version: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub details: Option<serde_json::Value>,
}

#[derive(Serialize, Deserialize)]
pub struct AllHealthResponse {
    pub status: String,
    pub services: serde_json::Map<String, serde_json::Value>,
}

#[derive(Serialize, Deserialize)]
pub struct VaultSecret {
    pub service: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub key: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub value: Option<serde_json::Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Serialize, Deserialize)]
pub struct DatabaseQueryResponse {
    pub status: String,
    pub database: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub result: Option<serde_json::Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Serialize, Deserialize)]
pub struct CacheResponse {
    pub status: String,
    pub key: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub value: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Deserialize)]
pub struct CacheSetRequest {
    pub value: String,
    #[serde(default)]
    pub ttl: Option<u64>,
}

#[derive(Serialize, Deserialize)]
pub struct MessagingResponse {
    pub status: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub queue: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Deserialize)]
pub struct PublishMessageRequest {
    pub message: String,
}
