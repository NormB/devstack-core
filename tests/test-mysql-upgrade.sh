#!/bin/bash
################################################################################
# Tests for the upgrade of MySQL from 8.0 to 8.4 (scripts/upgrade-mysql.sh)
################################################################################
# Fills a MySQL 8.0 and upgrades it, with docker-compose.yml, init-approle.sh
# and a Vault in development mode, and checks that
#
#   1. 8.4 refuses to start on the data of 8.0, and leaves it as it is; the
#      permission to upgrade is used up by 8.0, but not by a start that fails
#      before MySQL runs
#   2. the script refuses to work on the MySQL of another checkout, to upgrade
#      when accounts could not log in to 8.4 or MySQL is not in the backup, to
#      touch a volume that it did not make, and to go back to an interrupted copy
#   3. when 8.4 or 8.0 cannot start: rollback puts the data back once, and never
#      replaces data of 8.0 that may be newer than the copy
#   4. after an upgrade that died half way, and a rollback that died half way,
#      rollback brings back 8.0 and its data; a failing Docker does not make the
#      script give bad advice
#   5. 8.4 goes on with an upgrade that died, and rollback works even when the
#      volume of MySQL is gone; a copy stays when MySQL has new data that was not
#      made from it
#   6. the upgrade keeps all data, 8.4 starts again afterwards, 8.0 refuses the
#      data of 8.4, and rollback brings back 8.0 and its data
#   7. a backup made with 8.0 can be restored into a new, empty 8.4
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
  reds=$((reds + 1))
}
reds=0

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

# refused <text>: the last upgrade-mysql.sh has said this, and no command that
# deletes a volume
refused() { grep -qF "$1" "$WORK/out" && ! grep -q "volume rm" "$WORK/out"; }

# Waits until the log of dev-mysql has a text
wait_for_log() {
  for _ in $(seq 600); do
    if grep -q "$1" <<< "$(docker logs dev-mysql 2>&1)"; then
      return 0
    fi
    sleep 0.1
  done
  return 1
}

# Takes the Vault login away from MySQL, so that it cannot start, and gives it back
login_off() { mv "$config/approles/mysql/role-id" "$WORK/role-id"; }
login_on() { mv "$WORK/role-id" "$config/approles/mysql/role-id"; }

in_volume() { docker run --rm --entrypoint sh -v "$VOLUME:/data" "$OLD_IMAGE" -c "$1"; }

# rows_stay <test> <reason>: a rollback is refused and leaves a row written just before
rows_stay() {
  mysql root "$root_password" -e "INSERT INTO dev_database.own VALUES (4)"
  if upgrade rollback --yes || ! refused "$2"; then
    failed "$1"
  fi
  wait_for_version 8.0
  if [ "$(mysql root "$root_password" -e "SELECT COUNT(*) FROM dev_database.own WHERE n = 4")" != 1 ]; then
    failed "$1: the new row is still there"
  fi
  mysql root "$root_password" -e "DELETE FROM dev_database.own WHERE n = 4"
  expect_state "$1"
}

# A new data directory is set up by a temporary MySQL, which answers too
wait_for_first_start() {
  wait_for_log "MySQL init process done" || failed "MySQL creates new data"
}

# in_copy <command>: runs it in the volume of the copy, read-only
in_copy() { docker run --rm --entrypoint sh -v "${VOLUME}_8_0:/data:ro" "$OLD_IMAGE" -c "$1"; }

# MySQL 8.0 gets a new, empty volume, beside a copy that was put back
copy_stays_beside_new_data() {
  docker rm -f dev-mysql > /dev/null
  docker volume rm "$VOLUME" > /dev/null
  COMPOSE_FILE="$COMPOSE_FILE:$OLD_COMPOSE" docker compose up -d --no-deps mysql
  wait_for_first_start
  wait_for_version 8.0
  if upgrade upgrade --yes || ! refused "${VOLUME}_8_0 holds other data"; then
    failed "an upgrade keeps a copy that was not made from the volume in use"
  fi
  if upgrade rollback --yes || ! refused "${VOLUME}_8_0 holds other data"; then
    failed "a rollback does not replace data that was not made from the copy"
  fi
  in_copy "[ -e /data/.put-back ] && [ -e /data/dev_database/own.ibd ]" ||
    failed "a copy that was not made from the volume in use is still there"
  pass "a copy that was not made from the volume in use is still there"
}

# Starts an upgrade, and kills MySQL 8.4 while it changes the data
upgrade_and_kill() {
  local pid status=0
  bash scripts/upgrade-mysql.sh upgrade --yes > "$WORK/out" 2>&1 &
  pid=$!
  # At full speed the upgrade takes two seconds, too short to hit it reliably
  wait_for_log "MySQL upgrades the data now" || failed "8.4 starts to upgrade the data"
  docker update --cpus 0.2 dev-mysql > /dev/null
  wait_for_log "Server upgrade from '80046' to .* started" || failed "8.4 starts to upgrade the data"
  docker kill dev-mysql > /dev/null
  echo "Killed at $(date -u +%T.%3N)"
  docker update --cpus 2 dev-mysql > /dev/null
  wait "$pid" || status=$?
  cat "$WORK/out"
  backup_ids+=("$(grep -o 'backups/[0-9]\{8\}_[0-9]\{6\}' "$WORK/out" | head -n 1 | cut -d/ -f2)")
  if grep "Server upgrade from .* completed" <<< "$(docker logs dev-mysql 2>&1)"; then
    failed "8.4 was killed before it finished"
  fi
  if [ "$status" -eq 0 ] || ! refused "Go back with: bash scripts/upgrade-mysql.sh rollback"; then
    failed "an upgrade that died names the way back"
  fi
  pass "an upgrade that died names the way back"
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

OLD_IMAGE=$(docker inspect -f '{{.Config.Image}}' dev-mysql)

# 1.
start_new
wait_for_log "upgrade-mysql.sh upgrade" || failed "8.4 refuses the data of 8.0"
start_old
expect_state "8.4 refuses the data of 8.0 and leaves it as it is"

# upgrade-mysql.sh was killed before 8.4 started, and the owner stays on 8.0
docker exec dev-mysql touch /var/lib/mysql/.devstack-upgrade
for _ in 1 2; do
  docker restart -t 60 dev-mysql > /dev/null
  wait_for_version 8.0
done
expect_state "8.0 uses up the permission to upgrade, and starts again"

docker exec dev-mysql touch /var/lib/mysql/.devstack-upgrade
docker stop -t 60 dev-mysql > /dev/null
if docker compose run --rm -T --no-deps -e VAULT_APPROLE_DIR=/none mysql > "$WORK/out" 2>&1; then
  failed "8.4 does not start without its Vault login"
fi
cat "$WORK/out"
grep -q "/none" "$WORK/out" || failed "8.4 gets as far as its Vault login"
docker run --rm --entrypoint test -v "$VOLUME:/data:ro" \
  "$(docker inspect -f '{{.Config.Image}}' dev-mysql)" -e /data/.devstack-upgrade ||
  failed "a start that fails before MySQL runs keeps the permission to upgrade"
start_old
expect_state "a start that fails before MySQL runs keeps the permission to upgrade"

# 2.
if COMPOSE_PROJECT_NAME=other upgrade upgrade --yes || ! refused "but this directory uses"; then
  failed "the script refuses the MySQL of another checkout"
fi
pass "the script refuses the MySQL of another checkout"

mysql root "$root_password" -e "CREATE USER 'old'@'%' IDENTIFIED WITH mysql_native_password BY 'old-password'"
if upgrade upgrade --yes || ! refused "'old'@'%'"; then
  failed "the upgrade stops for an account with mysql_native_password"
fi
mysql root "$root_password" -e "DROP USER 'old'@'%'"
wait_for_version 8.0
expect_state "the upgrade stops for an account with mysql_native_password"

if upgrade upgrade --yes --skip mysql || ! refused "MySQL is not in the backup"; then
  failed "the upgrade stops when MySQL is not in the backup"
fi
wait_for_version 8.0
expect_state "the upgrade stops when MySQL is not in the backup"
sleep 1 # the name of a backup is the second it started in

docker volume create "${VOLUME}_8_0" > /dev/null
docker run --rm --entrypoint sh -v "${VOLUME}_8_0:/data" "$OLD_IMAGE" -c "echo mine > /data/mine"
if upgrade upgrade --yes || ! refused "did not make the volume ${VOLUME}_8_0"; then
  failed "an upgrade keeps a volume that the script did not make"
fi
if upgrade rollback --yes || ! refused "did not make the volume ${VOLUME}_8_0"; then
  failed "a rollback keeps a volume that the script did not make"
fi
in_copy "grep -q mine /data/mine" > /dev/null 2>&1 || failed "a volume that the script did not make is still there"
upgrade rollback --yes || true # the old script has upgraded and gone back above
wait_for_version 8.0
copy_stays_beside_new_data
echo "REDS: $reds"
exit "$((reds > 0))"
expect_state "a volume that the script did not make is still there"
docker volume rm "${VOLUME}_8_0" > /dev/null

# A docker whose container dies after it has emptied a volume and before it
# copies; with DIES=script, upgrade-mysql.sh dies at that moment
mkdir "$WORK/bin2"
cat > "$WORK/bin2/docker" << 'EOF'
#!/bin/bash
script=${*: -1}
if [ "$1" = run ] && [[ "$script" == *"cp -a"* ]]; then
  "$REAL_DOCKER" "${@:1:$#-1}" "${script%%cp -a*}"
  if [ "$DIES" = script ]; then
    kill -9 "$PPID"
  fi
  exit 137
fi
exec "$REAL_DOCKER" "$@"
EOF
chmod +x "$WORK/bin2/docker"
REAL_DOCKER=$(command -v docker)
export REAL_DOCKER
if DIES=script PATH="$WORK/bin2:$PATH" upgrade upgrade --yes; then
  failed "the script dies while it copies"
fi
sleep 1 # the name of a backup is the second it started in
start_old
if upgrade rollback --yes || ! refused "was interrupted"; then
  failed "the rollback refuses an interrupted copy"
fi
wait_for_version 8.0
expect_state "the rollback refuses an interrupted copy"

# 3.
login_off
if upgrade upgrade --yes || ! refused "Go back with"; then
  failed "the upgrade fails when 8.4 cannot log in to Vault"
fi
if upgrade rollback --yes || ! refused "8.0 is back"; then
  failed "a rollback says that the data is back when 8.0 does not start"
fi
login_on
upgrade check || failed "8.0 starts after a rollback in which it did not"
wait_for_version 8.0
expect_state "a rollback brings back the data when 8.0 does not start at first"
rows_stay "a rollback in which 8.0 did not start cannot be repeated" "was put back already"

login_off
if upgrade upgrade --yes || ! refused "Go back with"; then
  failed "the upgrade fails when 8.4 cannot log in to Vault"
fi
docker rm -f dev-mysql > /dev/null
login_on
start_old
rows_stay "a rollback does not replace data of 8.0 with an older copy" "may be newer than the copy"
if upgrade upgrade --yes || ! refused "cannot know which"; then
  failed "an upgrade keeps a complete copy beside data of 8.0"
fi
pass "an upgrade keeps a complete copy beside data of 8.0"

# 8.4 was killed before it wrote mysql_upgrade_history
docker rm -f -v dev-mysql > /dev/null
in_volume "touch /data/.devstack-upgrading"
start_new
wait_for_log "did not finish. Go back with" || failed "8.4 does not start on data it has begun to change"
if upgrade upgrade --yes || ! refused "did not finish. Go back with"; then
  failed "no new upgrade on data that 8.4 has begun to change"
fi
upgrade rollback --yes || failed "the rollback of data that 8.4 has begun to change"
wait_for_version 8.0
expect_state "the rollback of data that 8.4 has begun to change"

# 4.
upgrade_and_kill
if upgrade upgrade --yes || ! refused "Go back with"; then
  failed "no new upgrade on half upgraded data"
fi
pass "no new upgrade on half upgraded data"

mkdir "$WORK/bin"
cat > "$WORK/bin/docker" << EOF
#!/bin/bash
if [ "\$1" = run ]; then
  echo "docker: Error response from daemon: no space left on device" >&2
  exit 125
fi
exec "$(command -v docker)" "\$@"
EOF
chmod +x "$WORK/bin/docker"
if PATH="$WORK/bin:$PATH" upgrade rollback --yes || ! refused "Docker could not look into"; then
  failed "a rollback with a failing docker run gives no command to delete the copy"
fi
pass "a rollback with a failing docker run gives no command to delete the copy"

if DIES=docker PATH="$WORK/bin2:$PATH" upgrade rollback --yes || ! refused "run this again"; then
  failed "a rollback that died says so"
fi
in_volume "[ ! -e /data/mysql ]" || failed "the rollback died after it had deleted the data"
start_new
wait_for_log "Do it again with: bash scripts/upgrade-mysql.sh rollback" ||
  failed "8.4 creates no new data after a rollback that died"
if upgrade upgrade --yes || ! refused "Do it again with"; then
  failed "no upgrade after a rollback that died"
fi
pass "no MySQL and no upgrade after a rollback that died"
upgrade rollback --yes || failed "the rollback after a rollback that died"
wait_for_version 8.0
expect_state "the rollback after an upgrade and a rollback that died brings back 8.0 and its data"
rows_stay "a second rollback is refused and deletes nothing" "was put back already"

# 5.
upgrade_and_kill
start_new
wait_for_version 8.4
expect_state "8.4 goes on with an upgrade that died, and keeps all data"
docker rm -f dev-mysql > /dev/null
docker volume rm "$VOLUME" > /dev/null
if upgrade upgrade --yes || ! refused "is a complete copy"; then
  failed "the script points to the copy when the volume of MySQL is gone"
fi
pass "the script points to the copy when the volume of MySQL is gone"
start_new
wait_for_first_start
wait_for_version 8.4
if ! upgrade check || ! refused "${VOLUME}_8_0 holds other data"; then
  failed "the script points to the copy when 8.4 has created new data"
fi
pass "the script points to the copy when 8.4 has created new data"
if upgrade rollback --yes || ! refused "${VOLUME}_8_0 holds other data"; then
  failed "a rollback does not replace new data of 8.4"
fi
wait_for_version 8.4
pass "a rollback does not replace new data of 8.4"
docker rm -f dev-mysql > /dev/null
docker volume rm "$VOLUME" > /dev/null
upgrade rollback --yes || failed "the rollback without the volume of MySQL"
wait_for_version 8.0
expect_state "the rollback without the volume of MySQL brings back 8.0 and its data"

copy_stays_beside_new_data
docker rm -f dev-mysql > /dev/null
docker volume rm "$VOLUME" > /dev/null
upgrade rollback --yes || failed "a used copy can be put back when the volume is gone"
wait_for_version 8.0
expect_state "a used copy can be put back when the volume is gone"

# 6.
upgrade upgrade --yes || failed "the upgrade succeeds"
backup_of_old=$backup_id
wait_for_version 8.4
expect_state "the upgrade to 8.4 keeps all data"
docker compose restart mysql
wait_for_version 8.4
expect_state "8.4 starts again on the upgraded data"
if ! upgrade check || ! refused "${VOLUME}_8_0 is a complete copy"; then
  failed "the script names the complete copy when MySQL runs on 8.4"
fi
COMPOSE_FILE="$COMPOSE_FILE:$OLD_COMPOSE" docker compose up -d --no-deps mysql
wait_for_log "8.0 cannot use it" || failed "8.0 refuses the data of 8.4"
start_new
wait_for_version 8.4
expect_state "8.0 refuses the data of 8.4 and leaves it as it is"
upgrade rollback --yes || failed "the rollback after an upgrade"
wait_for_version 8.0
expect_state "the rollback after an upgrade brings back 8.0 and its data"

# 7.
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
