# Vector Service Policy
# This policy grants Vector minimal required access to Vault
# - Read credentials for PostgreSQL and MongoDB
# - Vector needs these credentials to collect metrics from both databases

# Allow reading PostgreSQL credentials
path "secret/data/postgres" {
  capabilities = ["read"]
}

# Allow reading MongoDB credentials
path "secret/data/mongodb" {
  capabilities = ["read"]
}
