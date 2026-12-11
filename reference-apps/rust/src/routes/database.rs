//! Database example handlers (PostgreSQL, MySQL, MongoDB)

use actix_web::{HttpResponse, Responder};
use mysql_async::prelude::Queryable;

use crate::config::get_env_or;
use crate::models::DatabaseQueryResponse;
use crate::services::get_vault_secret;

pub async fn postgres_query() -> impl Responder {
    match get_vault_secret("postgres").await {
        Ok(creds) => {
            let host = get_env_or("POSTGRES_HOST", "postgres");
            let port = get_env_or("POSTGRES_PORT", "5432");
            let user = creds["user"].as_str().unwrap_or("devuser");
            let password = creds["password"].as_str().unwrap_or("");
            let database = creds["database"].as_str().unwrap_or("devdb");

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

                    match client
                        .query_one(
                            "SELECT NOW()::text, 'Hello from PostgreSQL!' as message",
                            &[],
                        )
                        .await
                    {
                        Ok(row) => {
                            let timestamp: String = row.get(0);
                            let message: String = row.get(1);

                            HttpResponse::Ok().json(DatabaseQueryResponse {
                                status: "success".to_string(),
                                database: "PostgreSQL".to_string(),
                                result: Some(serde_json::json!({
                                    "timestamp": timestamp,
                                    "message": message
                                })),
                                error: None,
                            })
                        }
                        Err(e) => HttpResponse::InternalServerError().json(DatabaseQueryResponse {
                            status: "error".to_string(),
                            database: "PostgreSQL".to_string(),
                            result: None,
                            error: Some(format!("Query failed: {}", e)),
                        }),
                    }
                }
                Err(e) => HttpResponse::InternalServerError().json(DatabaseQueryResponse {
                    status: "error".to_string(),
                    database: "PostgreSQL".to_string(),
                    result: None,
                    error: Some(format!("Connection failed: {}", e)),
                }),
            }
        }
        Err(e) => HttpResponse::ServiceUnavailable().json(DatabaseQueryResponse {
            status: "error".to_string(),
            database: "PostgreSQL".to_string(),
            result: None,
            error: Some(e),
        }),
    }
}

pub async fn mysql_query() -> impl Responder {
    match get_vault_secret("mysql").await {
        Ok(creds) => {
            let host = get_env_or("MYSQL_HOST", "mysql");
            let port: u16 = get_env_or("MYSQL_PORT", "3306").parse().unwrap_or(3306);
            let user = creds["user"].as_str().unwrap_or("devuser");
            let password = creds["password"].as_str().unwrap_or("");
            let database = creds["database"].as_str().unwrap_or("devdb");

            let opts = mysql_async::OptsBuilder::default()
                .ip_or_hostname(host)
                .tcp_port(port)
                .user(Some(user))
                .pass(Some(password))
                .db_name(Some(database));

            match mysql_async::Conn::new(opts).await {
                Ok(mut conn) => {
                    match conn
                        .query_first::<(String, String), _>(
                            "SELECT NOW(), 'Hello from MySQL!' as message",
                        )
                        .await
                    {
                        Ok(Some((timestamp, message))) => {
                            let _ = conn.disconnect().await;
                            HttpResponse::Ok().json(DatabaseQueryResponse {
                                status: "success".to_string(),
                                database: "MySQL".to_string(),
                                result: Some(serde_json::json!({
                                    "timestamp": timestamp,
                                    "message": message
                                })),
                                error: None,
                            })
                        }
                        Ok(None) => {
                            let _ = conn.disconnect().await;
                            HttpResponse::InternalServerError().json(DatabaseQueryResponse {
                                status: "error".to_string(),
                                database: "MySQL".to_string(),
                                result: None,
                                error: Some("No result returned".to_string()),
                            })
                        }
                        Err(e) => {
                            let _ = conn.disconnect().await;
                            HttpResponse::InternalServerError().json(DatabaseQueryResponse {
                                status: "error".to_string(),
                                database: "MySQL".to_string(),
                                result: None,
                                error: Some(format!("Query failed: {}", e)),
                            })
                        }
                    }
                }
                Err(e) => HttpResponse::InternalServerError().json(DatabaseQueryResponse {
                    status: "error".to_string(),
                    database: "MySQL".to_string(),
                    result: None,
                    error: Some(format!("Connection failed: {}", e)),
                }),
            }
        }
        Err(e) => HttpResponse::ServiceUnavailable().json(DatabaseQueryResponse {
            status: "error".to_string(),
            database: "MySQL".to_string(),
            result: None,
            error: Some(e),
        }),
    }
}

pub async fn mongodb_query() -> impl Responder {
    match get_vault_secret("mongodb").await {
        Ok(creds) => {
            let host = get_env_or("MONGODB_HOST", "mongodb");
            let port = get_env_or("MONGODB_PORT", "27017");
            let user = creds["user"].as_str().unwrap_or("devuser");
            let password = creds["password"].as_str().unwrap_or("");

            let uri = format!(
                "mongodb://{}:{}@{}:{}/?authSource=admin",
                user, password, host, port
            );

            match mongodb::Client::with_uri_str(&uri).await {
                Ok(client) => {
                    let db = client.database("test");
                    let collection = db.collection::<mongodb::bson::Document>("test");

                    let doc = mongodb::bson::doc! {
                        "message": "Hello from MongoDB!",
                        "timestamp": chrono::Utc::now().to_rfc3339()
                    };

                    match collection.insert_one(doc.clone()).await {
                        Ok(_) => HttpResponse::Ok().json(DatabaseQueryResponse {
                            status: "success".to_string(),
                            database: "MongoDB".to_string(),
                            result: Some(serde_json::json!({
                                "message": doc.get_str("message").unwrap_or("Unknown message"),
                                "timestamp": doc.get_str("timestamp").unwrap_or("Unknown timestamp")
                            })),
                            error: None,
                        }),
                        Err(e) => HttpResponse::InternalServerError().json(DatabaseQueryResponse {
                            status: "error".to_string(),
                            database: "MongoDB".to_string(),
                            result: None,
                            error: Some(format!("Insert failed: {}", e)),
                        }),
                    }
                }
                Err(e) => HttpResponse::InternalServerError().json(DatabaseQueryResponse {
                    status: "error".to_string(),
                    database: "MongoDB".to_string(),
                    result: None,
                    error: Some(format!("Connection failed: {}", e)),
                }),
            }
        }
        Err(e) => HttpResponse::ServiceUnavailable().json(DatabaseQueryResponse {
            status: "error".to_string(),
            database: "MongoDB".to_string(),
            result: None,
            error: Some(e),
        }),
    }
}
