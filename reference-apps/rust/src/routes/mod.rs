//! Route handlers for the DevStack Core Reference API

pub mod cache;
pub mod database;
pub mod health;
pub mod messaging;
pub mod redis_cluster;
pub mod root;
pub mod vault;

// Re-export all handlers for easy access
pub use cache::{delete_cache, get_cache, set_cache};
pub use database::{mongodb_query, mysql_query, postgres_query};
pub use health::{
    health_all, health_mongodb, health_mysql, health_postgres, health_rabbitmq, health_redis,
    health_simple, health_vault,
};
pub use messaging::{publish_message, queue_info};
pub use redis_cluster::{
    redis_cluster_info, redis_cluster_nodes, redis_cluster_slots, redis_node_info,
};
pub use root::root;
pub use vault::{get_secret, get_secret_key};
