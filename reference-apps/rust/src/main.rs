//! DevStack Core Reference API - Rust Implementation
//!
//! Reference implementation of infrastructure integration patterns with Vault,
//! PostgreSQL, MySQL, MongoDB, Redis, and RabbitMQ.
//!
//! **Note**: This is reference code for learning, not production-ready.

use actix_cors::Cors;
use actix_web::{middleware, web, App, HttpServer};
use std::env;

mod config;
mod metrics;
mod models;
mod routes;
mod services;

#[cfg(test)]
mod tests;

#[actix_web::main]
async fn main() -> std::io::Result<()> {
    env_logger::init_from_env(env_logger::Env::new().default_filter_or("info"));

    metrics::register_metrics();

    let port = env::var("HTTP_PORT")
        .unwrap_or_else(|_| "8004".to_string())
        .parse::<u16>()
        .unwrap_or(8004);

    log::info!("Starting Rust Reference API on port {}", port);

    HttpServer::new(|| {
        let cors = Cors::permissive();

        App::new()
            .wrap(cors)
            .wrap(middleware::Logger::default())
            .route("/", web::get().to(routes::root))
            .route("/metrics", web::get().to(metrics::metrics))
            // Health check routes
            .service(
                web::scope("/health")
                    .route("/", web::get().to(routes::health_simple))
                    .route("/vault", web::get().to(routes::health_vault))
                    .route("/postgres", web::get().to(routes::health_postgres))
                    .route("/mysql", web::get().to(routes::health_mysql))
                    .route("/mongodb", web::get().to(routes::health_mongodb))
                    .route("/redis", web::get().to(routes::health_redis))
                    .route("/rabbitmq", web::get().to(routes::health_rabbitmq))
                    .route("/all", web::get().to(routes::health_all)),
            )
            // Vault example routes
            .service(
                web::scope("/examples/vault")
                    .route("/secret/{service_name}", web::get().to(routes::get_secret))
                    .route(
                        "/secret/{service_name}/{key}",
                        web::get().to(routes::get_secret_key),
                    ),
            )
            // Database example routes
            .service(
                web::scope("/examples/database")
                    .route("/postgres/query", web::get().to(routes::postgres_query))
                    .route("/mysql/query", web::get().to(routes::mysql_query))
                    .route("/mongodb/query", web::get().to(routes::mongodb_query)),
            )
            // Cache example routes
            .service(
                web::scope("/examples/cache")
                    .route("/{key}", web::get().to(routes::get_cache))
                    .route("/{key}", web::post().to(routes::set_cache))
                    .route("/{key}", web::delete().to(routes::delete_cache)),
            )
            // Messaging example routes
            .service(
                web::scope("/examples/messaging")
                    .route("/publish/{queue}", web::post().to(routes::publish_message))
                    .route(
                        "/queue/{queue_name}/info",
                        web::get().to(routes::queue_info),
                    ),
            )
            // Redis cluster routes
            .service(
                web::scope("/redis")
                    .route("/cluster/nodes", web::get().to(routes::redis_cluster_nodes))
                    .route("/cluster/slots", web::get().to(routes::redis_cluster_slots))
                    .route("/cluster/info", web::get().to(routes::redis_cluster_info))
                    .route(
                        "/nodes/{node_name}/info",
                        web::get().to(routes::redis_node_info),
                    ),
            )
    })
    .bind(("0.0.0.0", port))?
    .run()
    .await
}
