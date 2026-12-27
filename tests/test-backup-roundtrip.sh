#!/bin/bash
################################################################################
# Tests for devstack backup, verify and restore: a round trip with real data
################################################################################
# Starts PostgreSQL, MySQL, MongoDB and Forgejo with the accounts that
# vault-bootstrap.sh creates, fills them, and checks that
#
#   1. devstack backup and verify succeed
#   2. a backup fails, and names the service, when one service refuses the login
#      or does not run, and --skip leaves a service out
#   3. devstack restore refuses a damaged backup
#   4. devstack restore brings everything back into new, empty services with a
#      new Vault and so with new passwords
#   5. an encrypted backup replaces data that changed after it
#
# Uses the container names of the DevStack, because the devstack command does,
# and stops if one of them exists.
#
# Needs Docker, network access, curl, jq, gpg and scripts/requirements.txt.
#
# Usage: bash tests/test-backup-roundtrip.sh
#
# Exit Codes:
#   0 - All tests passed
#   1 - A test failed, or the services it needs did not start
################################################################################

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

SERVICES=(vault postgres mysql mongodb forgejo)
NAME="backup-test-$$"
WORK="$(mktemp -d)"
OWNER=owner:Owner-Password-1
backup_ids=()

for service in "${SERVICES[@]}"; do
  if docker inspect -f '{{.Id}}' "dev-$service" > /dev/null 2>&1; then
    echo "dev-$service exists: this test cannot run next to a DevStack"
    exit 1
  fi
done

remove_services() {
  docker rm -f -v "${SERVICES[@]/#/dev-}" > /dev/null 2>&1 || true
  docker volume rm "$NAME-postgres" "$NAME-mysql" "$NAME-mongodb" "$NAME-forgejo" > /dev/null 2>&1 || true
}

cleanup() {
  remove_services
  docker network rm "$NAME" > /dev/null 2>&1 || true
  for id in "${backup_ids[@]}"; do
    rm -rf "backups/$id"
  done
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

# Waits until a command succeeds
wait_for() {
  local what=$1
  shift
  for _ in $(seq 180); do
    if "$@" > /dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  docker logs "dev-$what" 2>&1 | tail -n 30
  failed "$what starts"
}

vault() {
  docker exec -e VAULT_ADDR=http://127.0.0.1:8200 -e VAULT_TOKEN="$vault_token" dev-vault vault "$@"
}

secret() { vault kv get -field="$2" "secret/$1"; }

# Each of these logs in over the network, where a password is always required.
postgres() {
  docker exec -e PGPASSWORD="$2" dev-postgres \
    sh -c 'exec psql -X -At -v ON_ERROR_STOP=1 -h "$(hostname -i)" "$@"' sh -U "$1" "${@:3}"
}
mysql() {
  docker exec -e MYSQL_PWD="$2" dev-mysql mysql -h 127.0.0.1 -N -B -u "$1" "${@:3}"
}
mongo() {
  docker exec dev-mongodb mongosh "mongodb://127.0.0.1/$4?serverSelectionTimeoutMS=30000" --quiet \
    -u "$1" -p "$2" --authenticationDatabase "$3" --eval "$5"
}
forgejo() {
  curl -sf -u "$OWNER" -H 'Content-Type: application/json' \
    "http://$(docker port dev-forgejo 3000 | head -n 1)/api/v1/$1" "${@:2}"
}

forgejo_answers() { curl -sf "http://$(docker port dev-forgejo 3000 | head -n 1)/api/healthz"; }

# Starts all services empty, with new credentials
start_services() {
  vault_token=$(openssl rand -hex 16)
  docker run -d --quiet --name dev-vault --network "$NAME" --cap-add IPC_LOCK \
    -p 127.0.0.1::8200 -e VAULT_DEV_ROOT_TOKEN_ID="$vault_token" \
    "$(compose_image hashicorp/vault)" server -dev > /dev/null
  wait_for vault vault status
  mkdir -p "$WORK/.config/vault"
  echo "$vault_token" > "$WORK/.config/vault/root-token"
  if ! HOME="$WORK" VAULT_TOKEN="$vault_token" \
    VAULT_ADDR="http://$(docker port dev-vault 8200 | head -n 1)" \
    bash configs/vault/scripts/vault-bootstrap.sh > "$WORK/bootstrap.log" 2>&1; then
    tail -n 20 "$WORK/bootstrap.log"
    failed "vault-bootstrap.sh runs"
  fi
  pg_user=$(secret postgres user)
  pg_password=$(secret postgres password)
  my_user=$(secret mysql user)
  my_password=$(secret mysql password)
  my_root_password=$(secret mysql root_password)
  mongo_user=$(secret mongodb user)
  mongo_password=$(secret mongodb password)

  # The variables that configs/*/scripts/init-approle.sh export
  docker run -d --quiet --name dev-postgres --network "$NAME" --network-alias postgres \
    -v "$NAME-postgres:/var/lib/postgresql" \
    -v "$PWD/configs/postgres:/docker-entrypoint-initdb.d:ro" \
    -e POSTGRES_USER="$pg_user" -e POSTGRES_PASSWORD="$pg_password" \
    -e POSTGRES_DB="$(secret postgres database)" \
    -e POSTGRES_INITDB_ARGS="--encoding=UTF8 --locale=C" \
    "$(compose_image postgres)" > /dev/null
  docker run -d --quiet --name dev-mysql --network "$NAME" \
    -v "$NAME-mysql:/var/lib/mysql" \
    -e MYSQL_ROOT_PASSWORD="$my_root_password" -e MYSQL_USER="$my_user" \
    -e MYSQL_PASSWORD="$my_password" -e MYSQL_DATABASE="$(secret mysql database)" \
    "$(compose_image mysql)" mysqld \
    --character-set-server=utf8mb4 --collation-server=utf8mb4_unicode_ci > /dev/null
  docker run -d --quiet --name dev-mongodb --network "$NAME" \
    -v "$NAME-mongodb:/data/db" \
    -e MONGO_INITDB_ROOT_USERNAME="$mongo_user" -e MONGO_INITDB_ROOT_PASSWORD="$mongo_password" \
    "$(compose_image mongo)" > /dev/null
  # The images take connections over the network only after their first setup.
  wait_for postgres postgres "$pg_user" "$pg_password" -d forgejo -c "SELECT 1"
  wait_for mysql mysql "$my_user" "$my_password" -e "SELECT 1"
  wait_for mongodb mongo "$mongo_user" "$mongo_password" admin admin "db.runCommand({ping: 1})"

  docker run -d --quiet --name dev-forgejo --network "$NAME" -p 127.0.0.1::3000 \
    -v "$NAME-forgejo:/data" \
    -e FORGEJO__database__DB_TYPE=postgres -e FORGEJO__database__HOST=postgres:5432 \
    -e FORGEJO__database__NAME=forgejo -e FORGEJO__database__USER="$pg_user" \
    -e FORGEJO__database__PASSWD="$pg_password" -e FORGEJO__security__INSTALL_LOCK=true \
    "$(sed -n 's/^FROM //p' configs/forgejo/Dockerfile)" > /dev/null
  wait_for forgejo forgejo_answers
}

# The accounts app_* are ones a developer added, with passwords of their own.
fill_services() {
  postgres "$pg_user" "$pg_password" -q -d dev_database -c "CREATE ROLE app_pg LOGIN PASSWORD 'app-pg'" \
    -c "CREATE DATABASE \"second-db\" OWNER app_pg" \
    -c "CREATE TABLE note (id int PRIMARY KEY, body text, raw bytea)" \
    -c "INSERT INTO note VALUES (1, 'Zürich ✓', '\\xff00fe'), (2, E'two\\nlines \\\\ and tab\\t', NULL)" \
    -c "GRANT SELECT ON note TO app_pg"
  postgres app_pg app-pg -q -d second-db -c "CREATE TABLE own AS SELECT generate_series(1, 1000) AS n"

  mysql root "$my_root_password" -e "
    CREATE USER 'app_my'@'%' IDENTIFIED BY 'app-my';
    CREATE DATABASE second_db;
    GRANT ALL ON second_db.* TO 'app_my'@'%';
    CREATE TABLE second_db.note (id int PRIMARY KEY, body text, raw blob);
    INSERT INTO second_db.note VALUES (1, _utf8mb4 x'5AC3BC7269636820F09F9A80', x'ff00fe'); -- pragma: allowlist secret
    CREATE FUNCTION second_db.twice(n int) RETURNS int DETERMINISTIC RETURN n * 2;
    CREATE TRIGGER second_db.fill BEFORE INSERT ON second_db.note FOR EACH ROW SET NEW.body = UPPER(NEW.body);
    CREATE EVENT second_db.never ON SCHEDULE AT '2037-01-01 00:00:00' DO DELETE FROM second_db.note;
    CREATE TABLE dev_database.own (n int);
    INSERT INTO dev_database.own VALUES (1), (2), (3);"

  mongo "$mongo_user" "$mongo_password" admin dev_database "
    db.note.insertOne({_id: 1, body: 'Zürich ✓', raw: BinData(0, '/wD+')});
    db.note.createIndex({body: 1}, {unique: true});
    db.getSiblingDB('second').own.insertMany([{_id: 1}, {_id: 2}]);
    db.getSiblingDB('second').createUser({user: 'app_mongo', pwd: 'app-mongo', roles: ['readWrite']});" > /dev/null # pragma: allowlist secret

  docker exec -u git dev-forgejo forgejo admin user create --username "${OWNER%%:*}" \
    --password "${OWNER#*:}" --email owner@example.com --admin --must-change-password=false > /dev/null
  forgejo user/repos -d '{"name": "code", "auto_init": true, "private": true}' > /dev/null
  forgejo repos/owner/code/contents/file.txt \
    -d "{\"message\": \"add file\", \"content\": \"$(printf 'line \377\n' | base64)\"}" > /dev/null
  forgejo repos/owner/code/issues -d '{"title": "Keep this issue"}' > /dev/null
}

# Prints everything that a backup has to bring back
state() {
  echo "== PostgreSQL"
  postgres "$pg_user" "$pg_password" -d dev_database -c "SELECT datname FROM pg_database ORDER BY 1" \
    -c "SELECT rolname, rolsuper FROM pg_roles WHERE rolname !~ '^pg_' ORDER BY 1"
  postgres app_pg app-pg -d dev_database -c "SELECT * FROM note ORDER BY id"
  postgres app_pg app-pg -d second-db -c "SELECT count(*), sum(n) FROM own"
  echo "== MySQL"
  mysql "$my_user" "$my_password" -e "SELECT * FROM dev_database.own ORDER BY n"
  mysql app_my app-my -e "SELECT id, HEX(body), HEX(raw), second_db.twice(21) FROM second_db.note"
  mysql root "$my_root_password" -e "SELECT user, host FROM mysql.user ORDER BY 1, 2; SHOW DATABASES;
    SELECT trigger_name FROM information_schema.triggers WHERE trigger_schema = 'second_db';
    SELECT event_name, status FROM information_schema.events WHERE event_schema = 'second_db'"
  echo "== MongoDB"
  mongo "$mongo_user" "$mongo_password" admin dev_database \
    "print(EJSON.stringify([db.note.find().toArray(), db.note.getIndexes(),
      db.getSiblingDB('admin').system.users.find({}, {_id: 1, roles: 1}).sort({_id: 1}).toArray()]))"
  mongo app_mongo app-mongo second second "print(EJSON.stringify(db.own.find().sort({_id: 1}).toArray()))"
  echo "== Forgejo"
  forgejo repos/owner/code/raw/file.txt | base64
  forgejo repos/owner/code/commits | jq -r '.[].sha'
  forgejo repos/owner/code/issues | jq -r '.[].title'
}

devstack() { HOME="$WORK" ./devstack "$@"; }

# Runs devstack backup; sets status, last_line and backup_id
backup() {
  status=0
  devstack backup "$@" > "$WORK/out" 2>&1 || status=$?
  cat "$WORK/out"
  last_line=$(grep -v '^ *$' "$WORK/out" | tail -n 1)
  backup_id=$(grep -o 'backups/[0-9]\{8\}_[0-9]\{6\}' "$WORK/out" | head -n 1 | cut -d/ -f2)
  backup_ids+=("$backup_id")
  sleep 1 # the name of a backup is the second it started in
}

expect_complete() {
  if [ "$status" -ne 0 ] || [[ "$last_line" != *"Backup completed"* ]]; then
    failed "$1"
  fi
  devstack verify "$backup_id" || failed "$1: verify"
  pass "$1"
}

expect_incomplete() {
  if [ "$status" -eq 0 ] || [[ "$last_line" != *"BACKUP INCOMPLETE: $2 not backed up"* ]]; then
    failed "$1"
  fi
  if devstack verify "$backup_id" > "$WORK/out" 2>&1; then
    failed "$1: verify"
  fi
  grep -q "$2: NOT IN BACKUP" "$WORK/out" || failed "$1: verify names $2"
  pass "$1"
}

expect_state() {
  wait_for forgejo forgejo_answers
  state > "$WORK/after"
  diff "$WORK/before" "$WORK/after" || failed "$1"
  pass "$1"
}

docker network create "$NAME" > /dev/null
start_services
fill_services
state > "$WORK/before"
cat "$WORK/before"

# 1.
backup
expect_complete "backup and verify succeed"
good=$backup_id

# 2.
vault kv patch secret/mysql root_password=wrong > /dev/null
backup
expect_incomplete "backup fails when MySQL refuses the login" MySQL
vault kv patch secret/mysql root_password="$my_root_password" > /dev/null

docker stop dev-mongodb > /dev/null
backup
expect_incomplete "backup fails when MongoDB does not run" MongoDB
backup --skip mongodb
expect_complete "backup --skip mongodb succeeds without MongoDB"
docker start dev-mongodb > /dev/null
wait_for mongodb mongo "$mongo_user" "$mongo_password" admin admin "db.runCommand({ping: 1})"

# 3.
damaged=20000101_000000
backup_ids+=("$damaged")
cp -r "backups/$good" "backups/$damaged"
echo "-- damaged" >> "backups/$damaged/mysql_all.sql"
if devstack restore "$damaged" <<< y > "$WORK/out" 2>&1 || ! grep -q "Nothing was restored" "$WORK/out"; then
  cat "$WORK/out"
  failed "restore refuses a damaged backup"
fi
expect_state "restore refuses a damaged backup"

# 4.
remove_services
start_services
devstack restore "$good" <<< y || failed "restore into empty services"
expect_state "restore into empty services brings everything back"

# 5.
(umask 077 && openssl rand -hex 16 > "$WORK/.config/vault/backup-passphrase")
backup --encrypt
expect_complete "backup --encrypt and verify succeed"
if grep -rl "Zürich" "backups/$backup_id"; then
  failed "backup --encrypt leaves no readable data"
fi
postgres "$pg_user" "$pg_password" -q -d dev_database -c "DROP TABLE note" -c "DROP DATABASE \"second-db\""
mysql root "$my_root_password" -e "DROP DATABASE second_db; DELETE FROM dev_database.own; DROP USER app_my"
mongo "$mongo_user" "$mongo_password" admin dev_database \
  "db.note.updateOne({_id: 1}, {\$set: {body: 'changed'}}); db.note.insertOne({_id: 2, body: 'new'});
   db.getSiblingDB('second').dropDatabase(); db.getSiblingDB('second').dropUser('app_mongo')" > /dev/null
forgejo repos/owner/code -X DELETE
devstack restore "$backup_id" <<< y || failed "restore an encrypted backup"
expect_state "restore of an encrypted backup replaces changed data"
