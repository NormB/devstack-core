#!/bin/bash
################################################################################
# Tests for the upgrade of MySQL from 8.0 to 8.4 (scripts/upgrade-mysql.sh)
################################################################################
# Fills a MySQL 8.0 and upgrades it, with docker-compose.yml, init-approle.sh
# and a Vault in development mode, and checks that
#
#   1. 8.4 refuses to start on the data of 8.0, and leaves it as it is
#   2. the script refuses to upgrade when accounts could not log in to 8.4, or
#      when MySQL is not in the backup
#   3. the upgrade keeps all data, and 8.4 starts again afterwards
#   4. rollback brings back 8.0 with the data from before the upgrade
#   5. a backup made with 8.0 can be restored into a new, empty 8.4
#
# Uses the names of the DevStack, because docker-compose.yml does, and stops if
# one of its containers or its MySQL volume exists.
#
# Needs Docker, network access, curl, jq and scripts/requirements.txt.
#
# Usage: bash tests/test-mysql-upgrade.sh
#
# Exit Codes:
#   0 - All tests passed
#   1 - A test failed, or the services it needs did not start
################################################################################

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK="$(mktemp -d)"
export HOME="$WORK"
export COMPOSE_PROJECT_NAME=mysql-upgrade-test
export COMPOSE_FILE="docker-compose.yml:$WORK/test.yml"
OLD_COMPOSE=configs/mysql/compose-8.0.yml
VOLUME="${COMPOSE_PROJECT_NAME}_mysql_data"
vault_token=$(openssl rand -hex 16)
backup_ids=()

for service in vault mysql; do
  if docker inspect -f '{{.Id}}' "dev-$service" > /dev/null 2>&1; then
    echo "dev-$service exists: this test cannot run next to a DevStack"
    exit 1
  fi
done

cleanup() {
  docker rm -f -v dev-mysql dev-vault > /dev/null 2>&1 || true
  docker compose --profile standard down -v > /dev/null 2>&1 || true
  docker volume rm "${VOLUME}_8_0" > /dev/null 2>&1 || true
  for id in ${backup_ids[@]+"${backup_ids[@]}"}; do
    rm -rf "backups/$id"
  done
  rm -rf "$WORK"
}
trap cleanup EXIT

pass() { echo "PASS: $1"; }

failed() {
  echo "FAIL: $1"
  docker logs --tail 30 dev-mysql 2>&1 || true
  exit 1
}

vault() {
  docker exec -i -e VAULT_ADDR=http://127.0.0.1:8200 -e VAULT_TOKEN="$vault_token" dev-vault vault "$@"
}

# mysql <user> <password> <arguments>: logs in over the network, where a
# password is always required
mysql() {
  docker exec -e MYSQL_PWD="$2" dev-mysql \
    mysql -h 127.0.0.1 --default-character-set=utf8mb4 -N -B -u "$1" "${@:3}"
}

# Waits until MySQL answers with a version that starts with $1
wait_for_version() {
  for _ in $(seq 120); do
    if mysql root "$root_password" -e "SELECT VERSION()" 2> /dev/null | grep -q "^$1\."; then
      return 0
    fi
    sleep 2
  done
  failed "MySQL $1 starts"
}

start_old() {
  COMPOSE_FILE="$COMPOSE_FILE:$OLD_COMPOSE" docker compose up -d --no-deps mysql
  wait_for_version 8.0
}

start_new() { docker compose up -d --no-deps mysql; }

upgrade() {
  local status=0
  bash scripts/upgrade-mysql.sh "$@" > "$WORK/out" 2>&1 || status=$?
  cat "$WORK/out"
  backup_id=$(grep -o 'backups/[0-9]\{8\}_[0-9]\{6\}' "$WORK/out" | head -n 1 | cut -d/ -f2) || true
  if [ -n "$backup_id" ]; then
    backup_ids+=("$backup_id")
  fi
  return "$status"
}

# Prints everything that an upgrade has to keep
state() {
  mysql root "$root_password" -e "
    SELECT user, host, plugin FROM mysql.user ORDER BY 1, 2;
    SHOW GRANTS FOR 'app'@'%';
    SELECT table_schema, table_name, table_type, engine, table_collation FROM information_schema.tables
      WHERE table_schema IN ('shop', 'dev_database') ORDER BY 1, 2;
    SELECT id, HEX(name), price, HEX(raw), doc, created, name_length FROM shop.item ORDER BY id;
    SELECT id, HEX(CONVERT(name USING utf8mb4)) FROM shop.old_latin1 ORDER BY id;
    SELECT * FROM shop.sale ORDER BY id;
    SELECT * FROM shop.sales_by_item ORDER BY 1;
    SELECT COUNT(*), SUM(n), BIT_XOR(CRC32(pad)) FROM shop.many;
    SELECT shop.twice(21);
    CALL shop.count_items();
    SELECT trigger_name, action_statement FROM information_schema.triggers WHERE trigger_schema = 'shop';
    SELECT event_name, status FROM information_schema.events WHERE event_schema = 'shop';
    SELECT constraint_name, table_name FROM information_schema.referential_constraints WHERE constraint_schema = 'shop'"
  mysql app app-password -e "SELECT COUNT(*) FROM shop.item"
  mysql "$user" "$password" -e "SELECT * FROM dev_database.own ORDER BY n"
}

expect_state() {
  state > "$WORK/after"
  diff "$WORK/before" "$WORK/after" || failed "$1"
  pass "$1"
}

fill() {
  mysql root "$root_password" -e "
    CREATE DATABASE shop;
    USE shop;
    CREATE TABLE item (id int AUTO_INCREMENT PRIMARY KEY, name varchar(50) NOT NULL, price decimal(8,2),
      raw blob, doc json, created timestamp NOT NULL DEFAULT '2024-02-29 12:00:00',
      name_length int AS (CHAR_LENGTH(name)) STORED, UNIQUE KEY (name), FULLTEXT KEY (name));
    INSERT INTO item (name, price, raw, doc) VALUES ('Zürich 🚀', 12.50, x'00ff27', '{\"a\": [1, 2]}'), ('plain', NULL, NULL, NULL);
    CREATE TABLE old_latin1 (id int PRIMARY KEY, name varchar(20)) CHARACTER SET latin1 ROW_FORMAT=COMPACT;
    INSERT INTO old_latin1 VALUES (1, 'Grüße');
    CREATE TABLE sale (id int PRIMARY KEY, item_id int NOT NULL, FOREIGN KEY (item_id) REFERENCES item (id));
    INSERT INTO sale VALUES (1, 1), (2, 1), (3, 2);
    CREATE TABLE many (n int PRIMARY KEY, pad varchar(200)) PARTITION BY HASH (n) PARTITIONS 4;
    SET SESSION cte_max_recursion_depth = 20000;
    INSERT INTO many WITH RECURSIVE s AS (SELECT 1 AS n UNION ALL SELECT n + 1 FROM s WHERE n < 20000)
      SELECT n, REPEAT(MD5(n), 5) FROM s;
    CREATE VIEW sales_by_item AS SELECT item_id, COUNT(*) AS sales FROM sale GROUP BY item_id;
    CREATE FUNCTION twice(n int) RETURNS int DETERMINISTIC RETURN n * 2;
    CREATE PROCEDURE count_items() SELECT COUNT(*) FROM item;
    CREATE TRIGGER no_free_item BEFORE UPDATE ON item FOR EACH ROW SET NEW.price = GREATEST(NEW.price, 1);
    CREATE EVENT never ON SCHEDULE AT '2037-01-01 00:00:00' DO DELETE FROM sale;
    CREATE USER 'app'@'%' IDENTIFIED BY 'app-password';
    GRANT SELECT, INSERT ON shop.* TO 'app'@'%';
    CREATE TABLE dev_database.own (n int);
    INSERT INTO dev_database.own VALUES (1), (2), (3);"
}

# The CI runner is amd64. Vault runs in development mode, without the volumes
# and the unsealing that the real one needs.
cat > "$WORK/test.yml" << EOF
services:
  vault:
    platform: !reset null
    entrypoint: ["docker-entrypoint.sh"]
    command: ["server", "-dev"]
    environment:
      VAULT_DEV_ROOT_TOKEN_ID: $vault_token
    volumes: !override []
  mysql:
    platform: !reset null
EOF

config="$WORK/.config/vault"
mkdir -p "$config/approles/mysql" "$config/certs/mysql"
echo "$vault_token" > "$config/root-token"
docker compose up -d vault
for _ in $(seq 30); do
  vault status > /dev/null 2>&1 && break
  sleep 1
done
if ! VAULT_TOKEN="$vault_token" bash configs/vault/scripts/vault-bootstrap.sh > "$WORK/out" 2>&1; then
  tail -n 20 "$WORK/out"
  failed "vault-bootstrap.sh runs"
fi
vault kv patch secret/mysql tls_enabled=false > /dev/null
vault policy write mysql - < configs/vault/policies/mysql-policy.hcl > /dev/null
vault auth enable approle > /dev/null
vault write auth/approle/role/mysql token_policies=mysql > /dev/null
vault read -field=role_id auth/approle/role/mysql/role-id > "$config/approles/mysql/role-id"
vault write -f -field=secret_id auth/approle/role/mysql/secret-id > "$config/approles/mysql/secret-id"
root_password=$(vault kv get -field=root_password secret/mysql)
user=$(vault kv get -field=user secret/mysql)
password=$(vault kv get -field=password secret/mysql)

start_old
fill
state > "$WORK/before"
cat "$WORK/before"

# 1.
start_new
refused=false
for _ in $(seq 30); do
  if grep -q "upgrade-mysql.sh" <<< "$(docker logs dev-mysql 2>&1)"; then
    refused=true
    break
  fi
  sleep 2
done
[ "$refused" = true ] || failed "8.4 refuses the data of 8.0"
start_old
expect_state "8.4 refuses the data of 8.0 and leaves it as it is"

# 2.
mysql root "$root_password" -e "CREATE USER 'old'@'%' IDENTIFIED WITH mysql_native_password BY 'old-password'"
if upgrade upgrade --yes || ! grep -q "'old'@'%'" "$WORK/out"; then
  failed "the upgrade stops for an account with mysql_native_password"
fi
mysql root "$root_password" -e "DROP USER 'old'@'%'"
wait_for_version 8.0
expect_state "the upgrade stops for an account with mysql_native_password"

if upgrade upgrade --yes --skip mysql || ! grep -q "MySQL is not in the backup" "$WORK/out"; then
  failed "the upgrade stops when MySQL is not in the backup"
fi
wait_for_version 8.0
expect_state "the upgrade stops when MySQL is not in the backup"
sleep 1 # the name of a backup is the second it started in

# 3.
upgrade upgrade --yes || failed "the upgrade succeeds"
backup_of_old=$backup_id
wait_for_version 8.4
expect_state "the upgrade to 8.4 keeps all data"
docker compose restart mysql
wait_for_version 8.4
expect_state "8.4 starts again on the upgraded data"

# 4.
mysql root "$root_password" -e "DROP DATABASE shop; INSERT INTO dev_database.own VALUES (4)"
upgrade rollback --yes || failed "the rollback succeeds"
wait_for_version 8.0
expect_state "the rollback brings back 8.0 and its data"

# 5.
docker rm -f dev-mysql > /dev/null
docker volume rm "$VOLUME" > /dev/null
start_new
wait_for_version 8.4
docker compose restart mysql
wait_for_version 8.4
./devstack restore "$backup_of_old" <<< y || failed "restore a backup of 8.0 into 8.4"
wait_for_version 8.4
expect_state "a backup of 8.0 can be restored into a new 8.4"
if ! mysql root "$root_password" -e "SHOW GRANTS" | grep -q SET_ANY_DEFINER; then
  failed "root has the privileges of 8.4 after the restore"
fi
pass "root has the privileges of 8.4 after the restore"
