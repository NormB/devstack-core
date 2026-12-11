//! Health check handlers for each backing service

use actix_web::{HttpResponse, Responder};
use mysql_async::prelude::Queryable;

use crate::config::get_env_or;
use crate::models::{AllHealthResponse, HealthResponse};
use crate::services::get_vault_secret;

pub async fn health_simple() -> impl Responder {
    let response = HealthResponse {
        status: "healthy".to_string(),
        timestamp: Some(chrono::Utc::now().to_rfc3339()),
        version: None,
        error: None,
        details: None,
    };
    HttpResponse::Ok().json(response)
}

pub async fn health_vault() -> impl Responder {
    let vault_addr = get_env_or("VAULT_ADDR", "http://vault:8200");

    match reqwest::get(format!("{}/v1/sys/health", vault_addr)).await {
        Ok(resp) if resp.status().is_success() => HttpResponse::Ok().json(HealthResponse {
            status: "healthy".to_string(),
            timestamp: Some(chrono::Utc::now().to_rfc3339()),
            version: None,
            error: None,
            details: None,
        }),
        _ => HttpResponse::ServiceUnavailable().json(HealthResponse {
            status: "unhealthy".to_string(),
            timestamp: Some(chrono::Utc::now().to_rfc3339()),
            version: None,
            error: Some("Vault unavailable".to_string()),
            details: None,
        }),
    }
}

pub async fn health_postgres() -> impl Responder {
    match check_postgres_health().await {
        Ok(response) => HttpResponse::Ok().json(response),
        Err(response) => HttpResponse::ServiceUnavailable().json(response),
    }
}

async fn check_postgres_health() -> Result<HealthResponse, Box<HealthResponse>> {
    // Get credentials from Vault
    let creds = get_vault_secret("postgres")
        .await
        .map_err(|e| HealthResponse {
            status: "unhealthy".to_string(),
            timestamp: Some(chrono::Utc::now().to_rfc3339()),
            version: None,
            error: Some(format!("Failed to get credentials: {}", e)),
            details: None,
        })?;

    let host = get_env_or("POSTGRES_HOST", "postgres");
    let port = get_env_or("POSTGRES_PORT", "5432");
    // Fallback defaults match Vault bootstrap credentials
    let user = creds["user"].as_str().unwrap_or("dev_admin");
    let password = creds["password"].as_str().unwrap_or("changeme");
    let database = creds["database"].as_str().unwrap_or("dev_database");

    let conn_str = format!(
        "host={} port={} user={} password={} dbname={}",
        host, port, user, password, database
    );

    match tokio_postgres::connect(&conn_str, tokio_postgres::NoTls).await {
        Ok((client, connection)) => {
            tokio::spawn(async move {
                if let Err(e) = connection.await {
                    log::error!("PostgreSQL connection error: {}", e);
                }
            });

            match client.query_one("SELECT version()", &[]).await {
                Ok(row) => {
                    let version: String = row.get(0);
                    Ok(HealthResponse {
                        status: "healthy".to_string(),
                        timestamp: Some(chrono::Utc::now().to_rfc3339()),
                        version: Some(
                            version
                                .split(',')
                                .next()
                                .map(|s| s.to_string())
                                .unwrap_or_else(|| "unknown".to_string()),
                        ),
                        error: None,
                        details: None,
                    })
                }
                Err(e) => Err(Box::new(HealthResponse {
                    status: "unhealthy".to_string(),
                    timestamp: Some(chrono::Utc::now().to_rfc3339()),
                    version: None,
                    error: Some(format!("Query failed: {}", e)),
                    details: None,
                })),
            }
        }
        Err(e) => Err(Box::new(HealthResponse {
            status: "unhealthy".to_string(),
            timestamp: Some(chrono::Utc::now().to_rfc3339()),
            version: None,
            error: Some(format!("Connection failed: {}", e)),
            details: None,
        })),
    }
}

pub async fn health_mysql() -> impl Responder {
    match check_mysql_health().await {
        Ok(response) => HttpResponse::Ok().json(response),
        Err(response) => HttpResponse::ServiceUnavailable().json(response),
    }
}

async fn check_mysql_health() -> Result<HealthResponse, Box<HealthResponse>> {
    let creds = get_vault_secret("mysql")
        .await
        .map_err(|e| HealthResponse {
            status: "unhealthy".to_string(),
            timestamp: Some(chrono::Utc::now().to_rfc3339()),
            version: None,
            error: Some(format!("Failed to get credentials: {}", e)),
            details: None,
        })?;

    let host = get_env_or("MYSQL_HOST", "mysql");
    let port: u16 = get_env_or("MYSQL_PORT", "3306").parse().unwrap_or(3306);
    // Fallback defaults match Vault bootstrap credentials
    let user = creds["user"].as_str().unwrap_or("dev_admin");
    let password = creds["password"].as_str().unwrap_or("changeme");
    let database = creds["database"].as_str().unwrap_or("dev_database");

    let opts = mysql_async::OptsBuilder::default()
        .ip_or_hostname(host)
        .tcp_port(port)
        .user(Some(user))
        .pass(Some(password))
        .db_name(Some(database));

    match mysql_async::Conn::new(opts).await {
        Ok(mut conn) => match conn.query_first::<String, _>("SELECT VERSION()").await {
            Ok(Some(version)) => {
                let _ = conn.disconnect().await;
                Ok(HealthResponse {
                    status: "healthy".to_string(),
                    timestamp: Some(chrono::Utc::now().to_rfc3339()),
                    version: Some(version),
                    error: None,
                    details: None,
                })
            }
            Ok(None) => {
                let _ = conn.disconnect().await;
                Err(Box::new(HealthResponse {
                    status: "unhealthy".to_string(),
                    timestamp: Some(chrono::Utc::now().to_rfc3339()),
                    version: None,
                    error: Some("No version returned".to_string()),
                    details: None,
                }))
            }
            Err(e) => {
                let _ = conn.disconnect().await;
                Err(Box::new(HealthResponse {
                    status: "unhealthy".to_string(),
                    timestamp: Some(chrono::Utc::now().to_rfc3339()),
                    version: None,
                    error: Some(format!("Query failed: {}", e)),
                    details: None,
                }))
            }
        },
        Err(e) => Err(Box::new(HealthResponse {
            status: "unhealthy".to_string(),
            timestamp: Some(chrono::Utc::now().to_rfc3339()),
            version: None,
            error: Some(format!("Connection failed: {}", e)),
            details: None,
        })),
    }
}

pub async fn health_mongodb() -> impl Responder {
    match check_mongodb_health().await {
        Ok(response) => HttpResponse::Ok().json(response),
        Err(response) => HttpResponse::ServiceUnavailable().json(response),
    }
}

async fn check_mongodb_health() -> Result<HealthResponse, Box<HealthResponse>> {
    let creds = get_vault_secret("mongodb")
        .await
        .map_err(|e| HealthResponse {
            status: "unhealthy".to_string(),
            timestamp: Some(chrono::Utc::now().to_rfc3339()),
            version: None,
            error: Some(format!("Failed to get credentials: {}", e)),
            details: None,
        })?;

    let host = get_env_or("MONGODB_HOST", "mongodb");
    let port = get_env_or("MONGODB_PORT", "27017");
    // Fallback defaults match Vault bootstrap credentials
    let user = creds["user"].as_str().unwrap_or("dev_admin");
    let password = creds["password"].as_str().unwrap_or("changeme");

    let uri = format!(
        "mongodb://{}:{}@{}:{}/?authSource=admin",
        user, password, host, port
    );

    match mongodb::Client::with_uri_str(&uri).await {
        Ok(client) => {
            match client
                .database("admin")
                .run_command(mongodb::bson::doc! { "ping": 1 })
                .await
            {
                Ok(_) => Ok(HealthResponse {
                    status: "healthy".to_string(),
                    timestamp: Some(chrono::Utc::now().to_rfc3339()),
                    version: Some("MongoDB".to_string()),
                    error: None,
                    details: None,
                }),
                Err(e) => Err(Box::new(HealthResponse {
                    status: "unhealthy".to_string(),
                    timestamp: Some(chrono::Utc::now().to_rfc3339()),
                    version: None,
                    error: Some(format!("Ping failed: {}", e)),
                    details: None,
                })),
            }
        }
        Err(e) => Err(Box::new(HealthResponse {
            status: "unhealthy".to_string(),
            timestamp: Some(chrono::Utc::now().to_rfc3339()),
            version: None,
            error: Some(format!("Connection failed: {}", e)),
            details: None,
        })),
    }
}

pub async fn health_redis() -> impl Responder {
    match check_redis_health().await {
        Ok(response) => HttpResponse::Ok().json(response),
        Err(response) => HttpResponse::ServiceUnavailable().json(response),
    }
}

async fn check_redis_health() -> Result<HealthResponse, Box<HealthResponse>> {
    let creds = get_vault_secret("redis-1")
        .await
        .map_err(|e| HealthResponse {
            status: "unhealthy".to_string(),
            timestamp: Some(chrono::Utc::now().to_rfc3339()),
            version: None,
            error: Some(format!("Failed to get credentials: {}", e)),
            details: None,
        })?;

    let host = get_env_or("REDIS_HOST", "redis-1");
    let port = get_env_or("REDIS_PORT", "6379");
    let password = creds["password"].as_str().unwrap_or("");

    let url = format!("redis://:{}@{}:{}", password, host, port);

    match redis::Client::open(url) {
        Ok(client) => match client.get_multiplexed_async_connection().await {
            Ok(mut conn) => match redis::cmd("PING").query_async::<String>(&mut conn).await {
                Ok(_) => Ok(HealthResponse {
                    status: "healthy".to_string(),
                    timestamp: Some(chrono::Utc::now().to_rfc3339()),
                    version: None,
                    error: None,
                    details: None,
                }),
                Err(e) => Err(Box::new(HealthResponse {
                    status: "unhealthy".to_string(),
                    timestamp: Some(chrono::Utc::now().to_rfc3339()),
                    version: None,
                    error: Some(format!("PING failed: {}", e)),
                    details: None,
                })),
            },
            Err(e) => Err(Box::new(HealthResponse {
                status: "unhealthy".to_string(),
                timestamp: Some(chrono::Utc::now().to_rfc3339()),
                version: None,
                error: Some(format!("Connection failed: {}", e)),
                details: None,
            })),
        },
        Err(e) => Err(Box::new(HealthResponse {
            status: "unhealthy".to_string(),
            timestamp: Some(chrono::Utc::now().to_rfc3339()),
            version: None,
            error: Some(format!("Client creation failed: {}", e)),
            details: None,
        })),
    }
}

pub async fn health_rabbitmq() -> impl Responder {
    match check_rabbitmq_health().await {
        Ok(response) => HttpResponse::Ok().json(response),
        Err(response) => HttpResponse::ServiceUnavailable().json(response),
    }
}

async fn check_rabbitmq_health() -> Result<HealthResponse, Box<HealthResponse>> {
    let creds = get_vault_secret("rabbitmq")
        .await
        .map_err(|e| HealthResponse {
            status: "unhealthy".to_string(),
            timestamp: Some(chrono::Utc::now().to_rfc3339()),
            version: None,
            error: Some(format!("Failed to get credentials: {}", e)),
            details: None,
        })?;

    let host = get_env_or("RABBITMQ_HOST", "rabbitmq");
    let port = get_env_or("RABBITMQ_PORT", "5672");
    let user = creds["user"].as_str().unwrap_or("devuser");
    let password = creds["password"].as_str().unwrap_or("");
    let vhost = creds["vhost"].as_str().unwrap_or("dev_vhost");

    let url = format!("amqp://{}:{}@{}:{}/{}", user, password, host, port, vhost);

    match lapin::Connection::connect(&url, lapin::ConnectionProperties::default()).await {
        Ok(conn) => {
            let _ = conn.close(0, "Health check complete".into()).await;
            Ok(HealthResponse {
                status: "healthy".to_string(),
                timestamp: Some(chrono::Utc::now().to_rfc3339()),
                version: None,
                error: None,
                details: None,
            })
        }
        Err(e) => Err(Box::new(HealthResponse {
            status: "unhealthy".to_string(),
            timestamp: Some(chrono::Utc::now().to_rfc3339()),
            version: None,
            error: Some(format!("Connection failed: {}", e)),
            details: None,
        })),
    }
}

pub async fn health_all() -> impl Responder {
    let mut services = serde_json::Map::new();

    // Check Vault
    match reqwest::get(format!(
        "{}/v1/sys/health",
        get_env_or("VAULT_ADDR", "http://vault:8200")
    ))
    .await
    {
        Ok(resp) if resp.status().is_success() => {
            services.insert(
                "vault".to_string(),
                serde_json::json!({"status": "healthy"}),
            );
        }
        _ => {
            services.insert(
                "vault".to_string(),
                serde_json::json!({"status": "unhealthy"}),
            );
        }
    }

    // Check PostgreSQL
    services.insert(
        "postgres".to_string(),
        match check_postgres_health().await {
            Ok(h) => serde_json::to_value(h).unwrap_or_else(
                |_| serde_json::json!({"status": "error", "error": "Serialization failed"}),
            ),
            Err(h) => serde_json::to_value(h).unwrap_or_else(
                |_| serde_json::json!({"status": "error", "error": "Serialization failed"}),
            ),
        },
    );

    // Check MySQL
    services.insert(
        "mysql".to_string(),
        match check_mysql_health().await {
            Ok(h) => serde_json::to_value(h).unwrap_or_else(
                |_| serde_json::json!({"status": "error", "error": "Serialization failed"}),
            ),
            Err(h) => serde_json::to_value(h).unwrap_or_else(
                |_| serde_json::json!({"status": "error", "error": "Serialization failed"}),
            ),
        },
    );

    // Check MongoDB
    services.insert(
        "mongodb".to_string(),
        match check_mongodb_health().await {
            Ok(h) => serde_json::to_value(h).unwrap_or_else(
                |_| serde_json::json!({"status": "error", "error": "Serialization failed"}),
            ),
            Err(h) => serde_json::to_value(h).unwrap_or_else(
                |_| serde_json::json!({"status": "error", "error": "Serialization failed"}),
            ),
        },
    );

    // Check Redis
    services.insert(
        "redis".to_string(),
        match check_redis_health().await {
            Ok(h) => serde_json::to_value(h).unwrap_or_else(
                |_| serde_json::json!({"status": "error", "error": "Serialization failed"}),
            ),
            Err(h) => serde_json::to_value(h).unwrap_or_else(
                |_| serde_json::json!({"status": "error", "error": "Serialization failed"}),
            ),
        },
    );

    // Check RabbitMQ
    services.insert(
        "rabbitmq".to_string(),
        match check_rabbitmq_health().await {
            Ok(h) => serde_json::to_value(h).unwrap_or_else(
                |_| serde_json::json!({"status": "error", "error": "Serialization failed"}),
            ),
            Err(h) => serde_json::to_value(h).unwrap_or_else(
                |_| serde_json::json!({"status": "error", "error": "Serialization failed"}),
            ),
        },
    );

    let all_healthy = services
        .values()
        .all(|v| v.get("status").and_then(|s| s.as_str()) == Some("healthy"));

    let response = AllHealthResponse {
        status: if all_healthy { "healthy" } else { "degraded" }.to_string(),
        services,
    };

    HttpResponse::Ok().json(response)
}
