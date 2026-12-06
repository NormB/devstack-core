# HashiCorp Vault Configuration
# Development/Local Environment with File Storage Backend

# Storage backend - file storage for persistence
storage "file" {
  path = "/vault/data"
}

# Listener for HTTP API (TLS disabled for local dev)
listener "tcp" {
  address     = "0.0.0.0:8200"
  tls_disable = true
}

# API address
api_addr = "http://127.0.0.1:8200"

# UI enabled
ui = true

# Default lease duration: 7 days
default_lease_ttl = "168h"

# Maximum lease duration: 30 days
max_lease_ttl = "720h"

# mlock is off. Since 2.0.2 the official images run Vault as the unprivileged
# vault user without the IPC_LOCK capability, and HashiCorp's recommendation
# for them is disable_mlock = true with swap disabled or encrypted on the
# host:
# https://developer.hashicorp.com/vault/docs/v2.x/updates/important-changes#ipc_lock-requirement-removed
disable_mlock = true

# Log level
log_level = "info"
