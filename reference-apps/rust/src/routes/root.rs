//! Root endpoint handler

use actix_web::{HttpResponse, Responder};

use crate::models::{ApiInfo, ExampleEndpoints, RedisClusterEndpoints};

pub async fn root() -> impl Responder {
    let info = ApiInfo {
        name: "DevStack Core Reference API".to_string(),
        version: "1.1.0".to_string(),
        language: "Rust".to_string(),
        framework: "Actix-web".to_string(),
        description: "Rust reference implementation for infrastructure integration".to_string(),
        docs: "/docs".to_string(),
        health: "/health/all".to_string(),
        metrics: "/metrics".to_string(),
        redis_cluster: RedisClusterEndpoints {
            nodes: "/redis/cluster/nodes".to_string(),
            slots: "/redis/cluster/slots".to_string(),
            info: "/redis/cluster/info".to_string(),
            node_info: "/redis/nodes/{node_name}/info".to_string(),
        },
        examples: ExampleEndpoints {
            vault: "/examples/vault".to_string(),
            databases: "/examples/database".to_string(),
            cache: "/examples/cache".to_string(),
            messaging: "/examples/messaging".to_string(),
        },
        note: "This is a reference implementation, not production code".to_string(),
    };
    HttpResponse::Ok().json(info)
}
