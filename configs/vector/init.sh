#!/bin/bash
################################################################################
# Vector Initialization Script with Vault Integration
################################################################################
# This script initializes the Vector logging agent by fetching the PostgreSQL
# and MongoDB credentials from HashiCorp Vault. It writes each value to a file
# in /run/vector-secrets, a tmpfs that docker-compose.yml mounts, where the
# "credentials" secrets backend in vector.yaml reads it. Nothing is exported:
# Vector does not replace ${VAR} in its configuration since 0.57, and a
# password in the environment is readable in /proc/<pid>/environ.
#
# Vector is a high-performance observability data pipeline that collects,
# transforms, and routes logs and metrics. This script ensures it has the
# necessary credentials to connect to and monitor database services.
#
# The script performs the following operations:
# 1. Determines the Vault token from AppRole, environment, or file
# 2. Fetches PostgreSQL credentials (user, password, database)
# 3. Fetches MongoDB credentials (user, password)
# 4. Validates all credentials were successfully retrieved
# 5. Writes them to SECRETS_DIR
# 6. Starts Vector
#
# GLOBALS:
#   VAULT_ADDR - Vault server address (default: http://vault:8200)
#   VAULT_TOKEN - Vault authentication token (from env or file)
#   VAULT_APPROLE_DIR - Directory with the AppRole role-id and secret-id
#   SECRETS_DIR - Directory of the "credentials" backend in vector.yaml
#   RED, GREEN, BLUE, NC - ANSI color codes for terminal output
#   HOME - User home directory for token file path
#
# USAGE:
#   init.sh [vector-arguments]
#
#   Environment variables optional:
#     VAULT_ADDR - Vault server URL (default: http://vault:8200)
#     VAULT_TOKEN - Vault authentication token
#
#   Token resolution order:
#     1. AppRole credentials in VAULT_APPROLE_DIR
#     2. VAULT_TOKEN environment variable
#     3. ${HOME}/.config/vault/root-token file
#
# DEPENDENCIES:
#   - curl         - For HTTP requests to Vault API
#   - grep, cut    - For JSON parsing without jq
#   - vector       - Vector binary (in system PATH or /usr/bin/vector)
#
# EXIT CODES:
#   0 - Success (script replaces itself with vector via exec)
#   1 - Error (missing VAULT_TOKEN, failed to fetch credentials, invalid
#       credentials, vector binary not found)
#
# NOTES:
#   - Uses curl for Vault API requests (unlike Redis scripts that use wget)
#   - Parses JSON using grep/cut to avoid jq dependency
#   - Passes the Vault token and secret-id to curl on standard input, because
#     command-line arguments are visible in the process list
#   - Fetches credentials from these Vault paths:
#     * secret/data/postgres
#     * secret/data/mongodb
#   - All credentials are validated before starting Vector
#   - Vector binary location auto-detected via 'which' or defaults to /usr/bin/vector
#
# EXAMPLES:
#   # Using VAULT_TOKEN from environment
#   export VAULT_TOKEN=hvs.xxxxx
#   ./init.sh
#
#   # Using token from file (default location)
#   # Token at ${HOME}/.config/vault/root-token
#   ./init.sh
#
#   # With custom Vault address
#   export VAULT_ADDR=https://vault.example.com:8200
#   export VAULT_TOKEN=hvs.xxxxx
#   ./init.sh --config /etc/vector/vector.toml
################################################################################

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

echo -e "${BLUE}[Vector Init]${NC} Initializing Vector with Vault credentials..."

################################################################################
# Packages (curl, redis-tools) are pre-installed via Dockerfile
# No runtime installation needed
################################################################################

# Vault configuration
VAULT_ADDR="${VAULT_ADDR:-http://vault:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
VAULT_APPROLE_DIR="${VAULT_APPROLE_DIR:-}"

# The path of the "credentials" secrets backend in vector.yaml
SECRETS_DIR="/run/vector-secrets"

################################################################################
# Login to Vault with AppRole credentials
# Reads role-id and secret-id from VAULT_APPROLE_DIR and authenticates with Vault
# to obtain a client token. Sets VAULT_TOKEN global variable on success.
################################################################################
login_with_approle() {
  echo -e "${BLUE}[Vector Init]${NC} Authenticating with Vault using AppRole..."

  if [ ! -d "$VAULT_APPROLE_DIR" ]; then
    echo -e "${RED}[Vector Init]${NC} AppRole directory not found: $VAULT_APPROLE_DIR"
    exit 1
  fi

  local role_id_file="$VAULT_APPROLE_DIR/role-id"
  local secret_id_file="$VAULT_APPROLE_DIR/secret-id"

  if [ ! -f "$role_id_file" ] || [ ! -f "$secret_id_file" ]; then
    echo -e "${RED}[Vector Init]${NC} AppRole credentials not found in $VAULT_APPROLE_DIR"
    exit 1
  fi

  local role_id secret_id
  role_id=$(cat "$role_id_file")
  secret_id=$(cat "$secret_id_file")

  if [ -z "$role_id" ] || [ -z "$secret_id" ]; then
    echo -e "${RED}[Vector Init]${NC} Empty AppRole credentials"
    exit 1
  fi

  # Login with AppRole
  local response
  response=$(printf '{"role_id":"%s","secret_id":"%s"}' "$role_id" "$secret_id" |
    curl -sf -X POST \
      -H "Content-Type: application/json" \
      -d @- \
      "$VAULT_ADDR/v1/auth/approle/login" 2> /dev/null)

  if [ $? -ne 0 ] || [ -z "$response" ]; then
    echo -e "${RED}[Vector Init]${NC} AppRole login failed"
    exit 1
  fi

  VAULT_TOKEN=$(echo "$response" | grep -o '"client_token":"[^"]*"' | cut -d'"' -f4)

  if [ -z "$VAULT_TOKEN" ]; then
    echo -e "${RED}[Vector Init]${NC} Failed to obtain token from AppRole login"
    exit 1
  fi

  echo -e "${GREEN}[Vector Init]${NC} Successfully authenticated with AppRole"
}

################################################################################
# Resolve Vault token from AppRole, environment, or file
# Priority: VAULT_APPROLE_DIR > VAULT_TOKEN > root-token file
################################################################################
if [ -n "$VAULT_APPROLE_DIR" ] && [ -d "$VAULT_APPROLE_DIR" ]; then
  login_with_approle
elif [ -n "$VAULT_TOKEN" ]; then
  echo -e "${BLUE}[Vector Init]${NC} Using VAULT_TOKEN from environment"
elif [ -f "${HOME}/.config/vault/root-token" ]; then
  # Validate token file permissions before reading
  token_file="${HOME}/.config/vault/root-token"
  perms=$(stat -f "%OLp" "$token_file" 2> /dev/null || stat -c "%a" "$token_file" 2> /dev/null)

  if [ -z "$perms" ]; then
    echo -e "${RED}[Vector Init]${NC} Failed to read token file permissions"
    exit 1
  fi

  if [ "$perms" != "600" ] && [ "$perms" != "400" ]; then
    echo -e "${RED}[Vector Init]${NC} Token file has insecure permissions: $perms (expected 600 or 400)"
    exit 1
  fi

  VAULT_TOKEN=$(cat "$token_file")
  echo -e "${BLUE}[Vector Init]${NC} Loaded VAULT_TOKEN from $token_file (permissions: $perms)"
else
  echo -e "${RED}[Vector Init]${NC} No authentication method available (need VAULT_APPROLE_DIR, VAULT_TOKEN, or root-token file)"
  exit 1
fi

#######################################
# Fetch credentials from Vault KV store for a specific service
# Makes HTTP request to Vault API to retrieve credentials for the specified
# service name. Returns the raw JSON response on success.
# Globals:
#   VAULT_ADDR - Vault server address
#   VAULT_TOKEN - Vault authentication token
#   RED, BLUE, NC - ANSI color codes for output
# Arguments:
#   $1 - Service name (e.g., "postgres", "mongodb")
# Returns:
#   0 - Successfully fetched credentials
#   1 - Failed to fetch credentials from Vault
# Outputs:
#   Writes status messages to stdout
#   Writes JSON response to stdout on success
#   Writes error messages to stdout on failure
# Notes:
#   - Uses curl with -sf flags (silent, fail on error)
#   - Fetches from Vault path: /v1/secret/data/$service
#   - Captures both stdout and stderr from curl
#   - On failure, prints curl exit code and output for debugging
#######################################
fetch_credentials() {
  local service=$1
  local response
  local curl_exit

  echo -e "${BLUE}[Vector Init]${NC} Attempting to fetch $service credentials from $VAULT_ADDR..."

  response=$(printf 'X-Vault-Token: %s\n' "$VAULT_TOKEN" |
    curl -sf -H @- "$VAULT_ADDR/v1/secret/data/$service" 2>&1)
  curl_exit=$?

  if [ $curl_exit -ne 0 ]; then
    echo -e "${RED}[Vector Init]${NC} Failed to fetch credentials for $service (curl exit code: $curl_exit)"
    echo -e "${RED}[Vector Init]${NC} curl output: $response"
    return 1
  fi

  echo "$response"
}

#######################################
# Write one credential to the directory of the "credentials" secrets backend
# Globals:
#   SECRETS_DIR - Directory the backend reads
# Arguments:
#   $1 - Secret name, as in SECRET[credentials.<name>] in vector.yaml
#   $2 - Value
#######################################
write_secret() {
  (umask 077 && printf '%s' "$2" > "$SECRETS_DIR/$1")
}

################################################################################
# Fetch PostgreSQL credentials from Vault
################################################################################
echo -e "${BLUE}[Vector Init]${NC} Fetching PostgreSQL credentials..."
postgres_creds=$(fetch_credentials "postgres")
postgres_user=$(echo "$postgres_creds" | grep -o '"user":"[^"]*"' | cut -d'"' -f4) || true
postgres_password=$(echo "$postgres_creds" | grep -o '"password":"[^"]*"' | cut -d'"' -f4) || true
postgres_db=$(echo "$postgres_creds" | grep -o '"database":"[^"]*"' | cut -d'"' -f4) || true

################################################################################
# Fetch MongoDB credentials from Vault
################################################################################
echo -e "${BLUE}[Vector Init]${NC} Fetching MongoDB credentials..."
mongodb_creds=$(fetch_credentials "mongodb")
mongodb_user=$(echo "$mongodb_creds" | grep -o '"user":"[^"]*"' | cut -d'"' -f4) || true
mongodb_password=$(echo "$mongodb_creds" | grep -o '"password":"[^"]*"' | cut -d'"' -f4) || true

################################################################################
# Validate all credentials were successfully fetched and parsed
################################################################################
if [ -z "$postgres_user" ] || [ -z "$postgres_password" ] || [ -z "$postgres_db" ]; then
  echo -e "${RED}[Vector Init]${NC} Failed to parse PostgreSQL credentials"
  exit 1
fi

if [ -z "$mongodb_user" ] || [ -z "$mongodb_password" ]; then
  echo -e "${RED}[Vector Init]${NC} Failed to parse MongoDB credentials"
  exit 1
fi

################################################################################
# Hand the credentials to Vector
# SECRETS_DIR is not created here: without the tmpfs mount the passwords would
# end up in the container's writable layer on disk.
################################################################################
write_secret postgres_user "$postgres_user"
write_secret postgres_password "$postgres_password"
write_secret postgres_db "$postgres_db"
write_secret mongodb_user "$mongodb_user"
write_secret mongodb_password "$mongodb_password"

echo -e "${GREEN}[Vector Init]${NC} Credentials loaded successfully"
echo -e "${BLUE}[Vector Init]${NC} Starting Vector..."

################################################################################
# Start Vector
# Locates Vector binary using 'which' command or defaults to /usr/bin/vector,
# then replaces the current process with Vector using exec.
################################################################################
VECTOR_BIN=$(which vector || echo "/usr/bin/vector")
echo -e "${BLUE}[Vector Init]${NC} Using Vector binary at: $VECTOR_BIN"
exec "$VECTOR_BIN" "$@"
