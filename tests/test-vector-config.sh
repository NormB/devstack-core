#!/bin/bash
################################################################################
# Tests for configs/vector: init.sh and vector.yaml with the pinned image
################################################################################
# Starts Vector the way docker-compose.yml does, next to a Vault, a PostgreSQL
# and a MongoDB of its own, and checks that
#
#   1. vector validate accepts the configuration without a warning
#   2. Vector reads the PostgreSQL metrics, and logs in to MongoDB
#   3. neither password shows in Vector's arguments, environment, logs or
#      metrics
#
# Validation alone is not enough: Vector accepts a login that no database does,
# such as a ${VAR} it did not replace, and only reports <database>_up 0.
#
# MongoDB 8 moved fields of serverStatus that Vector's mongodb_metrics source
# requires, so no metrics can be expected from it until Vector supports them:
# https://github.com/vectordotdev/vector/issues/24261. Vector only gets as far
# as that error after a successful login, so test 2 accepts it.
#
# Needs Docker and network access; the images are the ones docker-compose.yml
# and configs/vector/Dockerfile pin. Does not touch a running DevStack.
#
# Usage: bash tests/test-vector-config.sh
#
# Exit Codes:
#   0 - All tests passed
#   1 - A test failed, or the services it needs did not start
################################################################################

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

NAME="vector-test-$$"
WORK="$(mktemp -d)"

cleanup() {
  docker rm -f -v "$NAME-vector" "$NAME-vault" "$NAME-postgres" "$NAME-mongodb" > /dev/null 2>&1 || true
  docker network rm "$NAME" > /dev/null 2>&1 || true
  docker rmi "$NAME" > /dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

pass() { echo "PASS: $1"; }

failed() {
  echo "FAIL: $1"
  exit 1
}

# Prints the image docker-compose.yml pins for a repository
compose_image() {
  sed -n "s|^ *image: *\($1:.*\)|\1|p" docker-compose.yml | head -n 1
}

vault() {
  docker exec -i -e VAULT_ADDR=http://127.0.0.1:8200 -e VAULT_TOKEN="$vault_token" \
    "$NAME-vault" vault "$@"
}

# Runs the Vector image with the mounts and settings of docker-compose.yml
run_vector() {
  docker run --network "$NAME" \
    -v "$PWD/configs/vector/init.sh:/init/init.sh:ro" \
    -v "$PWD/configs/vector/vector.yaml:/etc/vector/vector.yaml:ro" \
    -v /var/run/docker.sock:/var/run/docker.sock:ro \
    -v "$WORK/approle:/vault-approles/vector:ro" \
    --tmpfs /run/vector-secrets:mode=0700,size=64k \
    -e VAULT_ADDR=http://vault:8200 \
    -e VAULT_APPROLE_DIR=/vault-approles/vector \
    --entrypoint /init/init.sh \
    "$@"
}

vault_token=$(openssl rand -hex 16)
postgres_password=$(openssl rand -hex 16)
mongodb_password=$(openssl rand -hex 16)

docker build -q -t "$NAME" configs/vector > /dev/null
docker network create "$NAME" > /dev/null

docker run -d --quiet --name "$NAME-vault" --network "$NAME" --network-alias vault \
  --cap-add IPC_LOCK -e VAULT_DEV_ROOT_TOKEN_ID="$vault_token" \
  "$(compose_image hashicorp/vault)" server -dev > /dev/null
docker run -d --quiet --name "$NAME-postgres" --network "$NAME" --network-alias postgres \
  -v "$PWD/configs/postgres:/docker-entrypoint-initdb.d:ro" \
  -e POSTGRES_USER=dev_admin -e POSTGRES_PASSWORD="$postgres_password" \
  -e POSTGRES_DB=dev_database \
  "$(compose_image postgres)" > /dev/null
docker run -d --quiet --name "$NAME-mongodb" --network "$NAME" --network-alias mongodb \
  -e MONGO_INITDB_ROOT_USERNAME=dev_admin \
  -e MONGO_INITDB_ROOT_PASSWORD="$mongodb_password" \
  "$(compose_image mongo)" > /dev/null

for _ in $(seq 30); do
  vault status > /dev/null 2>&1 && break
  sleep 1
done
vault kv put secret/postgres user=dev_admin password="$postgres_password" database=dev_database > /dev/null
vault kv put secret/mongodb user=dev_admin password="$mongodb_password" database=dev_database > /dev/null
vault policy write vector - < configs/vault/policies/vector-policy.hcl > /dev/null
vault auth enable approle > /dev/null
vault write auth/approle/role/vector token_policies=vector > /dev/null
mkdir "$WORK/approle"
vault read -field=role_id auth/approle/role/vector/role-id > "$WORK/approle/role-id"
vault write -f -field=secret_id auth/approle/role/vector/secret-id > "$WORK/approle/secret-id"

# 1. The health checks would need the rest of the stack (Loki).
if run_vector --rm "$NAME" validate --skip-healthchecks --deny-warnings /etc/vector/vector.yaml; then
  pass "vector validate accepts configs/vector/vector.yaml"
else
  failed "vector validate accepts configs/vector/vector.yaml"
fi

# 2. Vector asks each database every 15 seconds and reports <database>_up 1
#    once it could log in and read every metric.
run_vector -d --name "$NAME-vector" "$NAME" --config /etc/vector/vector.yaml > /dev/null
metrics=""
logs=""
postgresql=""
mongodb=""
for _ in $(seq 60); do
  sleep 2
  metrics=$(docker exec "$NAME-vector" curl -sf http://127.0.0.1:9598/metrics) || continue
  logs=$(docker logs "$NAME-vector" 2>&1)
  if grep -Eq '^postgresql_up\{.*\} 1( |$)' <<< "$metrics"; then
    postgresql="Vector reads the PostgreSQL metrics"
  fi
  if grep -Eq '^mongodb_up\{.*\} 1( |$)' <<< "$metrics"; then
    mongodb="Vector reads the MongoDB metrics"
  elif grep -q 'missing field `transaction checkpoints`' <<< "$logs"; then
    mongodb="Vector logs in to MongoDB (no metrics: vectordotdev/vector#24261)"
  fi
  [ -z "$postgresql" ] || [ -z "$mongodb" ] || break
done
if [ -z "$postgresql" ] || [ -z "$mongodb" ]; then
  grep -E '^(postgresql|mongodb)_up' <<< "$metrics" || true
  grep -E 'component_id=(postgresql|mongodb)_metrics' <<< "$logs" | tail -n 10 || true
  failed "Vector reads the PostgreSQL metrics and logs in to MongoDB"
fi
pass "$postgresql"
pass "$mongodb"

# 3. /proc/1 is Vector itself: init.sh replaces itself with it.
visible=$(
  docker exec "$NAME-vector" cat /proc/1/cmdline /proc/1/environ | tr '\0' '\n'
  docker logs "$NAME-vector" 2>&1
  echo "$metrics"
)
if ! grep -q '^/etc/vector/vector.yaml$' <<< "$visible"; then
  failed "Vector's arguments are readable"
elif grep -qF -e "$postgres_password" -e "$mongodb_password" <<< "$visible"; then
  failed "no password in Vector's arguments, environment, logs or metrics"
else
  pass "no password in Vector's arguments, environment, logs or metrics"
fi
