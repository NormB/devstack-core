//! RabbitMQ messaging example handlers

use actix_web::{web, HttpResponse, Responder};

use crate::config::get_env_or;
use crate::models::{MessagingResponse, PublishMessageRequest};
use crate::services::get_vault_secret;

pub async fn publish_message(
    path: web::Path<String>,
    req_body: web::Json<PublishMessageRequest>,
) -> impl Responder {
    let queue = path.into_inner();
    let message = &req_body.message;

    match get_vault_secret("rabbitmq").await {
        Ok(creds) => {
            let host = get_env_or("RABBITMQ_HOST", "rabbitmq");
            let port = get_env_or("RABBITMQ_PORT", "5672");
            let user = creds["user"].as_str().unwrap_or("devuser");
            let password = creds["password"].as_str().unwrap_or("");
            let vhost = creds["vhost"].as_str().unwrap_or("dev_vhost");

            let url = format!("amqp://{}:{}@{}:{}/{}", user, password, host, port, vhost);

            match lapin::Connection::connect(&url, lapin::ConnectionProperties::default()).await {
                Ok(conn) => {
                    match conn.create_channel().await {
                        Ok(channel) => {
                            // Declare queue
                            match channel
                                .queue_declare(
                                    queue.as_str().into(),
                                    lapin::options::QueueDeclareOptions::default(),
                                    lapin::types::FieldTable::default(),
                                )
                                .await
                            {
                                Ok(_) => {
                                    // Publish message
                                    match channel
                                        .basic_publish(
                                            "".into(),
                                            queue.as_str().into(),
                                            lapin::options::BasicPublishOptions::default(),
                                            message.as_bytes(),
                                            lapin::BasicProperties::default(),
                                        )
                                        .await
                                    {
                                        Ok(_) => {
                                            let _ = conn.close(0, "Done".into()).await;
                                            HttpResponse::Ok().json(MessagingResponse {
                                                status: "published".to_string(),
                                                message: Some(message.clone()),
                                                queue: Some(queue),
                                                error: None,
                                            })
                                        }
                                        Err(e) => {
                                            let _ = conn.close(0, "Error".into()).await;
                                            HttpResponse::InternalServerError().json(
                                                MessagingResponse {
                                                    status: "error".to_string(),
                                                    message: None,
                                                    queue: Some(queue),
                                                    error: Some(format!("Publish failed: {}", e)),
                                                },
                                            )
                                        }
                                    }
                                }
                                Err(e) => {
                                    let _ = conn.close(0, "Error".into()).await;
                                    HttpResponse::InternalServerError().json(MessagingResponse {
                                        status: "error".to_string(),
                                        message: None,
                                        queue: Some(queue),
                                        error: Some(format!("Queue declare failed: {}", e)),
                                    })
                                }
                            }
                        }
                        Err(e) => {
                            let _ = conn.close(0, "Error".into()).await;
                            HttpResponse::InternalServerError().json(MessagingResponse {
                                status: "error".to_string(),
                                message: None,
                                queue: Some(queue),
                                error: Some(format!("Channel creation failed: {}", e)),
                            })
                        }
                    }
                }
                Err(e) => HttpResponse::InternalServerError().json(MessagingResponse {
                    status: "error".to_string(),
                    message: None,
                    queue: Some(queue),
                    error: Some(format!("Connection failed: {}", e)),
                }),
            }
        }
        Err(e) => HttpResponse::ServiceUnavailable().json(MessagingResponse {
            status: "error".to_string(),
            message: None,
            queue: Some(queue),
            error: Some(e),
        }),
    }
}

pub async fn queue_info(path: web::Path<String>) -> impl Responder {
    let queue_name = path.into_inner();

    match get_vault_secret("rabbitmq").await {
        Ok(creds) => {
            let host = get_env_or("RABBITMQ_HOST", "rabbitmq");
            let port = get_env_or("RABBITMQ_PORT", "5672");
            let user = creds["user"].as_str().unwrap_or("devuser");
            let password = creds["password"].as_str().unwrap_or("");
            let vhost = creds["vhost"].as_str().unwrap_or("dev_vhost");

            let url = format!("amqp://{}:{}@{}:{}/{}", user, password, host, port, vhost);

            match lapin::Connection::connect(&url, lapin::ConnectionProperties::default()).await {
                Ok(conn) => {
                    match conn.create_channel().await {
                        Ok(channel) => {
                            // Use passive=true to check if queue exists without creating it
                            // passive: check the queue exists without creating it.
                            let options = lapin::options::QueueDeclareOptions {
                                passive: true,
                                ..Default::default()
                            };

                            match channel
                                .queue_declare(
                                    queue_name.as_str().into(),
                                    options,
                                    lapin::types::FieldTable::default(),
                                )
                                .await
                            {
                                Ok(queue) => {
                                    let message_count = queue.message_count();
                                    let consumer_count = queue.consumer_count();
                                    let _ = conn.close(0, "Done".into()).await;
                                    HttpResponse::Ok().json(serde_json::json!({
                                        "queue": queue_name,
                                        "exists": true,
                                        "message_count": message_count,
                                        "consumer_count": consumer_count
                                    }))
                                }
                                Err(_) => {
                                    // Queue doesn't exist (passive declare failed)
                                    let _ = conn.close(0, "Done".into()).await;
                                    HttpResponse::Ok().json(serde_json::json!({
                                        "queue": queue_name,
                                        "exists": false,
                                        "message_count": null,
                                        "consumer_count": null
                                    }))
                                }
                            }
                        }
                        Err(e) => {
                            let _ = conn.close(0, "Error".into()).await;
                            HttpResponse::InternalServerError().json(serde_json::json!({
                                "error": format!("Channel creation failed: {}", e)
                            }))
                        }
                    }
                }
                Err(e) => HttpResponse::InternalServerError().json(serde_json::json!({
                    "error": format!("Connection failed: {}", e)
                })),
            }
        }
        Err(e) => HttpResponse::ServiceUnavailable().json(serde_json::json!({
            "error": e
        })),
    }
}
