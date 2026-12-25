//! Redis cache example handlers

use actix_web::{web, HttpResponse, Responder};

use crate::config::get_env_or;
use crate::models::{CacheResponse, CacheSetRequest};
use crate::services::get_vault_secret;

pub async fn get_cache(path: web::Path<String>) -> impl Responder {
    let key = path.into_inner();

    match get_vault_secret("redis-1").await {
        Ok(creds) => {
            let host = get_env_or("REDIS_HOST", "redis-1");
            let port = get_env_or("REDIS_PORT", "6379");
            let password = creds["password"].as_str().unwrap_or("");

            let url = format!("redis://:{}@{}:{}", password, host, port);

            match redis::Client::open(url) {
                Ok(client) => match client.get_multiplexed_async_connection().await {
                    Ok(mut conn) => {
                        match redis::cmd("GET")
                            .arg(&key)
                            .query_async::<Option<String>>(&mut conn)
                            .await
                        {
                            Ok(Some(value)) => HttpResponse::Ok().json(CacheResponse {
                                status: "found".to_string(),
                                key,
                                value: Some(value),
                                error: None,
                            }),
                            Ok(None) => HttpResponse::NotFound().json(CacheResponse {
                                status: "not_found".to_string(),
                                key,
                                value: None,
                                error: None,
                            }),
                            Err(e) => HttpResponse::InternalServerError().json(CacheResponse {
                                status: "error".to_string(),
                                key,
                                value: None,
                                error: Some(format!("GET failed: {}", e)),
                            }),
                        }
                    }
                    Err(e) => HttpResponse::InternalServerError().json(CacheResponse {
                        status: "error".to_string(),
                        key,
                        value: None,
                        error: Some(format!("Connection failed: {}", e)),
                    }),
                },
                Err(e) => HttpResponse::InternalServerError().json(CacheResponse {
                    status: "error".to_string(),
                    key,
                    value: None,
                    error: Some(format!("Client creation failed: {}", e)),
                }),
            }
        }
        Err(e) => HttpResponse::ServiceUnavailable().json(CacheResponse {
            status: "error".to_string(),
            key,
            value: None,
            error: Some(e),
        }),
    }
}

pub async fn set_cache(
    path: web::Path<String>,
    req_body: web::Json<CacheSetRequest>,
) -> impl Responder {
    let key = path.into_inner();
    let value = &req_body.value;
    let ttl = req_body.ttl;

    match get_vault_secret("redis-1").await {
        Ok(creds) => {
            let host = get_env_or("REDIS_HOST", "redis-1");
            let port = get_env_or("REDIS_PORT", "6379");
            let password = creds["password"].as_str().unwrap_or("");

            let url = format!("redis://:{}@{}:{}", password, host, port);

            match redis::Client::open(url) {
                Ok(client) => match client.get_multiplexed_async_connection().await {
                    Ok(mut conn) => {
                        let result = if let Some(ttl_seconds) = ttl {
                            redis::cmd("SETEX")
                                .arg(&key)
                                .arg(ttl_seconds)
                                .arg(value)
                                .query_async::<String>(&mut conn)
                                .await
                        } else {
                            redis::cmd("SET")
                                .arg(&key)
                                .arg(value)
                                .query_async::<String>(&mut conn)
                                .await
                        };

                        match result {
                            Ok(_) => HttpResponse::Ok().json(CacheResponse {
                                status: "stored".to_string(),
                                key,
                                value: Some(value.clone()),
                                error: None,
                            }),
                            Err(e) => HttpResponse::InternalServerError().json(CacheResponse {
                                status: "error".to_string(),
                                key,
                                value: None,
                                error: Some(format!("SET failed: {}", e)),
                            }),
                        }
                    }
                    Err(e) => HttpResponse::InternalServerError().json(CacheResponse {
                        status: "error".to_string(),
                        key,
                        value: None,
                        error: Some(format!("Connection failed: {}", e)),
                    }),
                },
                Err(e) => HttpResponse::InternalServerError().json(CacheResponse {
                    status: "error".to_string(),
                    key,
                    value: None,
                    error: Some(format!("Client creation failed: {}", e)),
                }),
            }
        }
        Err(e) => HttpResponse::ServiceUnavailable().json(CacheResponse {
            status: "error".to_string(),
            key,
            value: None,
            error: Some(e),
        }),
    }
}

pub async fn delete_cache(path: web::Path<String>) -> impl Responder {
    let key = path.into_inner();

    match get_vault_secret("redis-1").await {
        Ok(creds) => {
            let host = get_env_or("REDIS_HOST", "redis-1");
            let port = get_env_or("REDIS_PORT", "6379");
            let password = creds["password"].as_str().unwrap_or("");

            let url = format!("redis://:{}@{}:{}", password, host, port);

            match redis::Client::open(url) {
                Ok(client) => match client.get_multiplexed_async_connection().await {
                    Ok(mut conn) => {
                        match redis::cmd("DEL")
                            .arg(&key)
                            .query_async::<i32>(&mut conn)
                            .await
                        {
                            Ok(count) => HttpResponse::Ok().json(CacheResponse {
                                status: if count > 0 { "deleted" } else { "not_found" }.to_string(),
                                key,
                                value: None,
                                error: None,
                            }),
                            Err(e) => HttpResponse::InternalServerError().json(CacheResponse {
                                status: "error".to_string(),
                                key,
                                value: None,
                                error: Some(format!("DEL failed: {}", e)),
                            }),
                        }
                    }
                    Err(e) => HttpResponse::InternalServerError().json(CacheResponse {
                        status: "error".to_string(),
                        key,
                        value: None,
                        error: Some(format!("Connection failed: {}", e)),
                    }),
                },
                Err(e) => HttpResponse::InternalServerError().json(CacheResponse {
                    status: "error".to_string(),
                    key,
                    value: None,
                    error: Some(format!("Client creation failed: {}", e)),
                }),
            }
        }
        Err(e) => HttpResponse::ServiceUnavailable().json(CacheResponse {
            status: "error".to_string(),
            key,
            value: None,
            error: Some(e),
        }),
    }
}
