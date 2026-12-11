//! Vault example handlers for secret retrieval

use actix_web::{web, HttpResponse, Responder};

use crate::models::VaultSecret;
use crate::services::get_vault_secret;

pub async fn get_secret(path: web::Path<String>) -> impl Responder {
    let service_name = path.into_inner();

    match get_vault_secret(&service_name).await {
        Ok(data) => HttpResponse::Ok().json(VaultSecret {
            service: service_name,
            key: None,
            value: Some(data),
            error: None,
        }),
        Err(e) => HttpResponse::ServiceUnavailable().json(VaultSecret {
            service: service_name,
            key: None,
            value: None,
            error: Some(e),
        }),
    }
}

pub async fn get_secret_key(path: web::Path<(String, String)>) -> impl Responder {
    let (service_name, key) = path.into_inner();

    match get_vault_secret(&service_name).await {
        Ok(data) => {
            if let Some(value) = data.get(&key) {
                HttpResponse::Ok().json(VaultSecret {
                    service: service_name,
                    key: Some(key),
                    value: Some(value.clone()),
                    error: None,
                })
            } else {
                HttpResponse::NotFound().json(VaultSecret {
                    service: service_name,
                    key: Some(key),
                    value: None,
                    error: Some("Key not found".to_string()),
                })
            }
        }
        Err(e) => HttpResponse::ServiceUnavailable().json(VaultSecret {
            service: service_name,
            key: Some(key),
            value: None,
            error: Some(e),
        }),
    }
}
