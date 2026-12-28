#!/bin/bash
################################################################################
# Upgrade the MySQL data volume from 8.0 to 8.4, or go back
################################################################################
# MySQL 8.4 changes the data of 8.0 for good, so configs/mysql/scripts/
# init-approle.sh does not start 8.4 on such a volume. This script does it:
#
#   check     Starts MySQL 8.0 if needed and lists what would break in 8.4.
#             Changes nothing.
#   upgrade   Runs the check, makes a backup with ./devstack backup, stops
#             MySQL, copies its volume, and starts 8.4 on the original. Refuses
#             if ./devstack verify does not call the backup complete.
#   rollback  Puts the copy back and starts MySQL 8.0. Everything written to
#             MySQL since the upgrade is lost. Works once for each upgrade.
#
# Usage: bash scripts/upgrade-mysql.sh check
#        bash scripts/upgrade-mysql.sh upgrade [--yes] [options of devstack backup]
#        bash scripts/upgrade-mysql.sh rollback [--yes]
#
# Needs Docker, jq, and a running, unsealed Vault.
#
# Exit Codes:
#   0 - Done, or nothing to do
#   1 - Refused or failed; the message says what to do
################################################################################

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

# The compose file that puts the mysql service back on 8.0
OLD_COMPOSE=configs/mysql/compose-8.0.yml
COPY_LABEL=devstack.mysql-copy-id

info() { echo "[INFO] $1"; }

die() {
  echo "[ERROR] $1" >&2
  exit 1
}

confirm() {
  local answer
  if [ "$assume_yes" = false ]; then
    read -r -p "$1 [y/N]: " answer
    [[ "$answer" =~ ^[Yy]$ ]] || die "Cancelled. Nothing was changed."
  fi
}

# The compose files in use: from the environment, or .env as compose reads it
base_compose_files() {
  local files="${COMPOSE_FILE:-}"
  if [ -z "$files" ] && [ -f .env ]; then
    files=$(sed -n 's/^COMPOSE_FILE=//p' .env | tail -n 1)
  fi
  files="${files:-docker-compose.yml}"
  echo "${files//:$OLD_COMPOSE/}"
}

compose_new() { COMPOSE_FILE="$base_files" docker compose --profile standard "$@"; }
compose_old() { COMPOSE_FILE="$base_files:$OLD_COMPOSE" docker compose --profile standard "$@"; }

# Runs a shell script in a container that has only the given volumes
with_volumes() {
  local script=$1
  shift
  docker run --rm --network none --entrypoint sh "$@" "$new_image" -c "$script"
}

# Whether a volume exists. A Docker that does not answer is not a "no".
volume_exists() {
  local names
  names=$(docker volume ls -q) || die "Docker cannot list its volumes. Nothing was changed."
  grep -Fxq "$1" <<< "$names"
}

# Stops if dev-mysql belongs to another checkout. Sets container_exists.
look_at_container() {
  local id mounted
  id=$(docker ps -aq --filter 'name=^/dev-mysql$') || die "Docker cannot list its containers. Nothing was changed."
  container_exists=false
  if [ -n "$id" ]; then
    container_exists=true
    mounted=$(docker inspect -f \
      '{{range .Mounts}}{{if eq .Destination "/var/lib/mysql"}}{{.Name}}{{end}}{{end}}' dev-mysql) ||
      die "Docker cannot inspect dev-mysql. Nothing was changed."
    if [ "$mounted" != "$volume" ]; then
      die "dev-mysql uses the volume '$mounted', but this directory uses '$volume'.
  Run this in the directory that dev-mysql was started from. Nothing was changed."
    fi
  fi
}

# Sets data_state to
#   missing, empty  there is no data
#   half-put-back   a rollback did not finish; init-approle.sh starts no MySQL
#   8.4             8.4 created this data, or has begun or finished upgrading it
#   unfinished      8.4 was started to upgrade it, but did not get that far
#   prepared        8.4 may upgrade it, but no MySQL has started since the copy
#   older           data of 8.0
# and data_id to the ID of the last copy that was made from this volume
look_at_data() {
  local found
  data_state=missing
  data_id=""
  if volume_exists "$volume"; then
    # MySQL writes mysql_upgrade_history since 8.4, when it creates data or is
    # about to upgrade the system tables; if it dies then, its next start goes on.
    found=$(with_volumes '
      if [ -e /data/.devstack-rollback ]; then echo half-put-back
      elif [ ! -d /data/mysql ]; then echo empty
      elif [ -e /data/mysql_upgrade_history ]; then echo 8.4
      elif [ -e /data/.devstack-upgrading ]; then echo unfinished
      elif [ -e /data/.devstack-upgrade ]; then echo prepared
      else echo older; fi
      if [ -e /data/.devstack-copy-id ]; then cat /data/.devstack-copy-id; fi' -v "$volume:/data:ro") ||
      die "Docker could not look into the volume $volume. Nothing was changed."
    data_state=${found%%$'\n'*}
    data_id=${found#"$data_state"}
    data_id=${data_id#$'\n'}
  fi
}

# The ID that this script gave a copy as a label when it created the volume
label_of_copy() { docker volume inspect -f "{{index .Labels \"$COPY_LABEL\"}}" "$copy"; }

# Sets copy_state to missing, interrupted, complete or put-back, and copy_origin
# to same (made from the volume in use), other (from another one) or foreign (not
# made by this script). Call look_at_data first.
look_at_copy() {
  local id
  copy_state=missing
  copy_origin=same
  if volume_exists "$copy"; then
    copy_state=$(with_volumes '
      if [ -e /data/.put-back ]; then echo put-back
      elif [ -e /data/.copy-complete ]; then echo complete
      else echo interrupted; fi' -v "$copy:/data:ro") ||
      die "Docker could not look into the volume $copy. Nothing was changed; keep that volume."
    id=$(label_of_copy) || die "Docker cannot inspect the volume $copy. Nothing was changed; keep that volume."
    if [[ ! "$id" =~ ^[0-9a-f-]{36}$ ]]; then
      copy_origin=foreign
    elif [ "$id" != "$data_id" ]; then
      copy_origin=other
    fi
  fi
}

# Stops unless the copy was made by this script, from the volume in use
require_own_copy() {
  case "$copy_origin" in
    foreign) die "This script did not make the volume $copy, but needs that name for its copy.
  It may hold something that you need. Nothing was changed. How to go on: docs/UPGRADE_GUIDE.md" ;;
    other) die "The volume $copy holds other data of MySQL 8.0 than the volume in use, probably from
  before $volume was created anew. This script cannot know which of them you need.
  Nothing was changed. How to go on: docs/UPGRADE_GUIDE.md" ;;
  esac
}

# Asks, and stops if a volume has changed while the question was open
confirm_state() {
  local before="$data_state $data_id $copy_state $copy_origin"
  confirm "$1"
  if [ "$assume_yes" = false ]; then
    look_at_data
    look_at_copy
    if [ "$before" != "$data_state $data_id $copy_state $copy_origin" ]; then
      die "The volumes of MySQL have changed while this script waited for your answer. Nothing was changed; run it again."
    fi
  fi
}

read_root_password() {
  root_password=$(docker exec -e VAULT_ADDR=http://localhost:8200 \
    -e VAULT_TOKEN="$(cat ~/.config/vault/root-token)" \
    dev-vault vault kv get -field=root_password secret/mysql) ||
    die "Cannot read secret/mysql from Vault. Is dev-vault running and unsealed? Nothing was changed."
}

mysql_root() { MYSQL_PWD="$root_password" docker exec -e MYSQL_PWD dev-mysql mysql -u root -N -B -e "$1"; }

# Waits until dev-mysql answers with a version that starts with $1
wait_for_mysql() {
  local state version restarts
  restarts=$(docker inspect -f '{{.RestartCount}}' dev-mysql) || return 1
  for _ in $(seq 900); do
    version=$(mysql_root "SELECT VERSION()" 2> /dev/null) || version=""
    [[ "$version" != "$1".* ]] || return 0
    state=$(docker inspect -f '{{.State.Status}} {{.RestartCount}}' dev-mysql 2> /dev/null) || state=""
    [ "$state" = "running $restarts" ] || break
    sleep 2
  done
  docker logs --tail 30 dev-mysql >&2 || true
  return 1
}

# Everything a user created, by name
inventory() {
  mysql_root "
    SELECT 'table', table_schema, table_name, table_type FROM information_schema.tables
      WHERE table_schema NOT IN ('mysql', 'sys', 'information_schema', 'performance_schema')
    UNION ALL SELECT 'routine', routine_schema, routine_name, routine_type FROM information_schema.routines
      WHERE routine_schema <> 'sys'
    UNION ALL SELECT 'trigger', trigger_schema, trigger_name, '' FROM information_schema.triggers
      WHERE trigger_schema <> 'sys'
    UNION ALL SELECT 'event', event_schema, event_name, '' FROM information_schema.events
    UNION ALL SELECT 'account', user, host, '' FROM mysql.user
    ORDER BY 1, 2, 3, 4"
}

start_old() {
  if mysql_root "SELECT VERSION()" 2> /dev/null | grep -q '^8\.0\.'; then
    return 0
  fi
  info "Starting $old_image on the existing data..."
  # A container that keeps failing waits longer and longer between its starts
  if [ "$container_exists" = true ]; then
    docker stop -t 60 dev-mysql > /dev/null
  fi
  compose_old up -d --no-deps mysql
  wait_for_mysql 8.0 || die "MySQL 8.0 does not start on this data. Nothing was upgraded."
}

check() {
  local report natives
  start_old

  natives=$(mysql_root "SELECT CONCAT('  ', QUOTE(user), '@', QUOTE(host)) FROM mysql.user
    WHERE plugin = 'mysql_native_password' ORDER BY 1")
  if [ -n "$natives" ]; then
    echo "$natives" >&2
    die "These accounts cannot log in to 8.4, which turns mysql_native_password off. For each one:
  ALTER USER 'name'@'host' IDENTIFIED WITH caching_sha2_password BY 'password';"
  fi

  info "Running MySQL's own upgrade check..."
  # --no-wizard ignores a password from stdin, so it goes into an option file
  report=$(docker run --rm -i --network container:dev-mysql --entrypoint sh "$new_image" -c '
    umask 077
    cat > /tmp/login.cnf
    exec mysqlsh --defaults-file=/tmp/login.cnf --no-wizard --host=127.0.0.1 --user=root \
      -- util check-for-server-upgrade --output-format=JSON' <<< "[client]
password=$root_password") || true
  if ! jq -e 'has("errorCount")' <<< "$report" > /dev/null 2>&1; then
    echo "$report" >&2
    die "The upgrade check did not run."
  fi
  jq -r '.checksPerformed[] | (.detectedProblems // [])[]
    | "  \(.level): \(.dbObject // "-"): \(.description // "")"' <<< "$report"
  if [ "$(jq .errorCount <<< "$report")" -ne 0 ]; then
    die "Fix the lines marked Error first."
  fi
  info "Nothing stands in the way of 8.4."
}

make_backup() {
  local id
  ./devstack backup "$@" || die "No complete backup, so no upgrade. MySQL still runs on 8.0.
  To leave out another service that does not run, add for example: --skip mongodb"
  # shellcheck disable=SC2010 # the names are dates
  id=$(ls backups | grep -E '^[0-9]{8}_[0-9]{6}$' | tail -n 1)
  ./devstack verify "$id" || die "The backup $id is not complete, so no upgrade. MySQL still runs on 8.0."
  jq -e '.databases.mysql' "backups/$id/manifest.json" > /dev/null ||
    die "MySQL is not in the backup $id, so no upgrade. MySQL still runs on 8.0."
}

# Copies volume $1 to volume $2, replacing what is in it, and compares the files
copy_volume() {
  with_volumes 'set -e
    find /to -mindepth 1 ! -path /to/.devstack-rollback -delete
    cp -a /from/. /to/
    cd /from
    find . -type f -exec sha256sum {} + > /tmp/sums
    cd /to
    sha256sum --check --quiet /tmp/sums
    sync' -v "$1:/from:ro" -v "$2:/to"
}

upgrade() {
  local before id=""
  if [ -f .env ] && grep -q "^COMPOSE_FILE=.*$OLD_COMPOSE" .env; then
    die "Remove $OLD_COMPOSE from COMPOSE_FILE in .env first; it keeps MySQL on 8.0."
  fi

  check
  look_at_data # 8.0 has used up an unused permission to upgrade
  confirm_state "Back up everything, stop MySQL and upgrade it to 8.4?"
  make_backup "$@"
  before=$(inventory)
  # Left over from an upgrade that never reached 8.4, or put back already. 8.0
  # has just answered, and its data is in the backup.
  look_at_data
  look_at_copy
  require_own_copy
  case "$copy_state" in
    complete) die "A complete copy has appeared in $copy. Nothing was changed." ;;
    interrupted | put-back)
      info "Removing the volume $copy, an old copy of this data..."
      docker volume rm "$copy" > /dev/null
      ;;
  esac

  info "Stopping MySQL 8.0..."
  mysql_root "SET GLOBAL innodb_fast_shutdown = 0"
  docker stop -t 600 dev-mysql > /dev/null
  if [ "$(docker inspect -f '{{.State.ExitCode}}' dev-mysql)" -ne 0 ]; then
    compose_old up -d --no-deps mysql
    die "MySQL 8.0 did not stop cleanly. It was started again; nothing was upgraded."
  fi

  info "Copying its data to the volume $copy..."
  # The ID in both volumes tells later runs that the copy was made from this one.
  # From .copy-complete on, the copy may replace the original; .devstack-upgrade
  # lets 8.4 change the original.
  if ! {
    id=$(with_volumes 'tee /data/.devstack-copy-id < /proc/sys/kernel/random/uuid' -v "$volume:/data") &&
      docker volume create --label "$COPY_LABEL=$id" "$copy" > /dev/null &&
      [ "$(label_of_copy)" = "$id" ] &&
      copy_volume "$volume" "$copy" &&
      with_volumes 'touch /copy/.copy-complete && touch /data/.devstack-upgrade' \
        -v "$copy:/copy" -v "$volume:/data"
  }; then
    if [ -n "$id" ] && [ "$(label_of_copy 2> /dev/null)" = "$id" ]; then
      docker volume rm "$copy" > /dev/null || true
    fi
    compose_old up -d --no-deps mysql
    die "The copy failed; is the disk full? MySQL 8.0 was started again; nothing was upgraded."
  fi

  info "Starting $new_image; it upgrades the data now..."
  if ! compose_new up -d --no-deps mysql || ! wait_for_mysql 8.4; then
    die "MySQL 8.4 did not finish the upgrade. Go back with: bash scripts/upgrade-mysql.sh rollback"
  fi
  if ! diff <(echo "$before") <(inventory) >&2; then
    die "The lines above differ after the upgrade. Go back with: bash scripts/upgrade-mysql.sh rollback"
  fi

  info "MySQL runs on 8.4. When you are sure that you do not want to go back:
  docker volume rm $copy"
}

rollback() {
  if [ "$copy_state" = missing ]; then
    die "There is no volume $copy, so there is nothing to go back to. Nothing was changed.
  A backup can be restored into a new volume: docs/UPGRADE_GUIDE.md"
  fi
  if [ "$copy_origin" = foreign ]; then
    require_own_copy
  fi
  if [ "$copy_state" = interrupted ]; then
    die "The copy in $copy was interrupted, so it cannot be put back. Nothing was changed."
  fi
  # Data is replaced only if it was upgraded from this copy, and nobody can have
  # written to it with 8.0 since.
  case "$data_state" in
    missing | empty | half-put-back) ;;
    *)
      require_own_copy
      if [ "$copy_state" = put-back ]; then
        die "The copy in $copy was put back already. Doing it again would delete everything
  written to MySQL since then. Nothing was changed."
      fi
      if [ "$data_state" = older ]; then
        die "The data in use is that of MySQL 8.0 already, and it may be newer than the copy in
  $copy. Nothing was changed. How to go on: docs/UPGRADE_GUIDE.md"
      fi
      ;;
  esac
  confirm_state "Go back to MySQL 8.0? Everything written to MySQL since the upgrade is lost."

  if [ "$data_state" = missing ]; then
    compose_old up --no-start --no-deps mysql
    container_exists=true
  fi
  if [ "$container_exists" = true ]; then
    docker rm -f dev-mysql > /dev/null || die "Docker cannot remove dev-mysql. Its data was not changed."
  fi
  info "Putting the data of 8.0 back..."
  with_volumes 'touch /data/.devstack-rollback' -v "$volume:/data" ||
    die "Docker cannot write to the volume $volume. No data was deleted; run this again."
  # The copy is marked before 8.0 starts: from then on there can be newer data.
  if ! copy_volume "$copy" "$volume" ||
    ! with_volumes 'set -e
      touch /copy/.put-back
      rm -f /copy/.copy-complete /data/.copy-complete /data/.put-back
      rm /data/.devstack-rollback' -v "$copy:/copy" -v "$volume:/data"; then
    die "Copying failed; is the disk full? The data in $copy is complete and unchanged. Keep it, and run this again."
  fi
  if ! compose_old up -d --no-deps mysql || ! wait_for_mysql 8.0; then
    die "The data of 8.0 is back and was compared with the copy, but MySQL 8.0 does not answer.
  When the cause is gone, start it with: bash scripts/upgrade-mysql.sh check"
  fi

  info "MySQL runs on 8.0 again. To keep it there, add this line to .env:
  COMPOSE_FILE=$base_files:$OLD_COMPOSE
Without it, the next start uses 8.4, which refuses this data."
}

command="${1:-}"
shift || true
assume_yes=false
if [ "${1:-}" = "--yes" ]; then
  assume_yes=true
  shift
fi
case "$command" in
  check | upgrade | rollback) ;;
  *)
    die "Usage: bash scripts/upgrade-mysql.sh check | upgrade [--yes] [options of devstack backup] | rollback [--yes]"
    ;;
esac

command -v jq > /dev/null || die "jq is not installed."
docker info > /dev/null 2>&1 || die "Docker is not reachable. Start with: ./devstack start"

base_files=$(base_compose_files)
config=$(compose_new config --format json)
new_image=$(jq -r .services.mysql.image <<< "$config")
volume=$(jq -r .volumes.mysql_data.name <<< "$config")
old_image=$(compose_old config --format json | jq -r .services.mysql.image)
copy="${volume}_8_0"

look_at_container
look_at_data
look_at_copy

if [ "$command" != rollback ]; then
  go_back="Go back with: bash scripts/upgrade-mysql.sh rollback"
  case "$data_state" in
    older | prepared | unfinished) require_own_copy ;;
  esac
  case "$data_state:$copy_state" in
    8.4:*)
      read_root_password
      if mysql_root "SELECT VERSION()" 2> /dev/null | grep -q '^8\.4\.'; then
        info "MySQL runs on 8.4 already. There is nothing to upgrade."
        if [ "$copy_origin" = other ]; then
          info "The volume $copy holds other data of MySQL 8.0, probably from before $volume
  was created anew. If you miss data, look there: docs/UPGRADE_GUIDE.md"
        elif [ "$copy_state" = complete ]; then
          info "The volume $copy is a complete copy of the data of 8.0, from before
  the upgrade. If you miss data, it is there. A rollback puts it back, and deletes what MySQL has now."
        fi
        exit 0
      fi
      die "MySQL 8.4 has changed this data, but does not answer. Start it with ./devstack start;
  it finishes an interrupted upgrade by itself. If that does not help: docs/UPGRADE_GUIDE.md
  $([ "$copy_origin $copy_state" != "same complete" ] || echo "$go_back
  That loses everything written since the upgrade.")"
      ;;
    half-put-back:missing | half-put-back:interrupted)
      die "Going back to 8.0 did not finish, and there is no complete copy any more.
  Restore a backup into a new volume: docs/UPGRADE_GUIDE.md"
      ;;
    half-put-back:*)
      die "Going back to 8.0 did not finish. Do it again with: bash scripts/upgrade-mysql.sh rollback"
      ;;
    prepared:complete)
      die "MySQL 8.4 did not begin to upgrade this data. $go_back"
      ;;
    missing:complete | empty:complete | missing:put-back | empty:put-back)
      die "The MySQL data is gone, but $copy is a complete copy of it from 8.0. $go_back"
      ;;
    missing:* | empty:*)
      info "There is no MySQL data yet. The first start creates it with 8.4."
      exit 0
      ;;
    unfinished:complete)
      die "An upgrade of this data did not finish. $go_back"
      ;;
    unfinished:*)
      die "An upgrade of this data did not finish, and there is no complete copy to go back to.
  Restore a backup into a new volume: docs/UPGRADE_GUIDE.md"
      ;;
    older:complete)
      die "The data in use is from 8.0, and $copy is a complete copy from an earlier upgrade.
  This script cannot know which of them you need. Nothing was changed. How to go on: docs/UPGRADE_GUIDE.md"
      ;;
  esac
fi

read_root_password
"$command" "$@"
