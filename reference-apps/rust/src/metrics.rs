//! Prometheus metrics for the reference API

use actix_web::{HttpResponse, Responder};
use lazy_static::lazy_static;
use prometheus::{CounterVec, Encoder, HistogramVec, Opts, Registry, TextEncoder};

lazy_static! {
    pub static ref REGISTRY: Registry = Registry::new();
    pub static ref HTTP_REQUESTS_TOTAL: CounterVec = CounterVec::new(
        Opts::new("http_requests_total", "Total HTTP requests"),
        &["method", "endpoint", "status"]
    )
    .expect("Failed to create HTTP_REQUESTS_TOTAL metric");
    pub static ref HTTP_REQUEST_DURATION: HistogramVec = HistogramVec::new(
        prometheus::HistogramOpts::new("http_request_duration_seconds", "HTTP request latency"),
        &["method", "endpoint"]
    )
    .expect("Failed to create HTTP_REQUEST_DURATION metric");
}

pub fn register_metrics() {
    REGISTRY
        .register(Box::new(HTTP_REQUESTS_TOTAL.clone()))
        .ok();
    REGISTRY
        .register(Box::new(HTTP_REQUEST_DURATION.clone()))
        .ok();
}

pub async fn metrics() -> impl Responder {
    let encoder = TextEncoder::new();
    let metric_families = REGISTRY.gather();
    let mut buffer = vec![];

    match encoder.encode(&metric_families, &mut buffer) {
        Ok(_) => HttpResponse::Ok()
            .content_type("text/plain; version=0.0.4")
            .body(buffer),
        Err(e) => {
            HttpResponse::InternalServerError().body(format!("Failed to encode metrics: {}", e))
        }
    }
}
