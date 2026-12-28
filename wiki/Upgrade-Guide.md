# Upgrade & Migration Guide

**Version:** 2.0
**Last Updated:** 2025-12-30

Complete guide for upgrading DevStack Core versions, service versions, migrating between profiles, and implementing security features (AppRole authentication, TLS encryption).

> **Related Documentation:**
>
> - For disaster recovery procedures, see [DISASTER_RECOVERY.md](./DISASTER_RECOVERY.md)
> - For detailed rollback procedures, see [ROLLBACK_PROCEDURES.md](./ROLLBACK_PROCEDURES.md)

---

## Table of Contents

- [Version Upgrade Paths](#version-upgrade-paths)
- [Security Migration (AppRole & TLS)](#security-migration-approle--tls)
- [Service Version Upgrades](#service-version-upgrades)
- [Profile Migration](#profile-migration)
- [Database Migration Procedures](#database-migration-procedures)
- [Backward Compatibility](#backward-compatibility)
- [Rollback Procedures](#rollback-procedures)
- [Post-Upgrade Validation](#post-upgrade-validation)
- [Troubleshooting Common Issues](#troubleshooting-common-issues)
- [FAQ](#faq)

---

## Version Upgrade Paths

### v1.2.x → v1.3.0 (Current)

**Major Changes:**

- Introduction of service profiles (minimal, standard, full, reference)
- Python management CLI (devstack.py)
- Enhanced TLS certificate management
- 4-tier network segmentation
- AppRole authentication for all services

**Upgrade Steps:**

1. **Backup Current Environment**

   ```bash
   # Backup databases and Vault configuration
   ./devstack backup

   # Backup Vault keys and tokens
   cp -r ~/.config/vault ~/vault-backup-$(date +%Y%m%d)
   ```

2. **Stop All Services**

   ```bash
   ./devstack stop
   ```

3. **Update Repository**

   ```bash
   cd ~/devstack-core
   git fetch origin
   git checkout v1.3.0
   ```

4. **Update Dependencies**

   ```bash
   # Update Python dependencies (if using Python CLI)
   cd ~/devstack-core
   uv venv
   uv pip install -r scripts/requirements.txt
   ```

5. **Review Configuration Changes**

   ```bash
   # Compare .env files
   diff .env .env.example

   # Key new variables in v1.3.0:
   # - Profile-specific settings (configs/profiles/*.env)
   # - Network segmentation variables
   # - Enhanced TLS settings
   ```

6. **Choose Service Profile**

   ```bash
   # v1.2.x equivalent = standard profile
   # All services from v1.2.x = full profile

   # Start with standard profile (recommended)
   ./devstack start --profile standard
   ```

7. **Re-initialize Vault**

   ```bash
   # Vault keys preserved from backup, just unseal
   ./devstack vault-init
   ./devstack vault-bootstrap
   ```

8. **Re-initialize Redis Cluster** (if using standard/full)

   ```bash
   ./devstack redis-cluster-init
   ```

9. **Restore Databases** (optional)

   ```bash
   # List available backups
   ./devstack restore

   # Restore specific backup
   ./devstack restore 20250118_143022
   ```

10. **Verify Upgrade**

    ```bash
    # Run health checks
    ./devstack health

    # Check all services running
    docker compose ps

    # Verify Vault integration
    ./devstack vault-status
    ```

**Breaking Changes:**

- Service profile system requires explicit `--profile` flag
- Redis cluster now requires initialization script
- Network IPs changed with 4-tier segmentation (update firewall rules if accessing from other machines)

**Migration Time:** 20-30 minutes

---

### v1.1.x → v1.2.x

**Major Changes:**

- AppRole authentication introduced
- Enhanced observability stack
- PgBouncer connection pooling

**Upgrade Steps:**

1. Backup environment (see v1.2→v1.3 steps 1-2)
2. Update repository to v1.2.x tag
3. Review `.env.example` for new variables
4. Start services with `./devstack start`
5. Run AppRole setup: `./scripts/vault-bootstrap.sh`
6. Verify AppRole authentication working

**Migration Time:** 15-20 minutes

---

### v1.0.x → v1.1.x

**Major Changes:**

- Initial Vault integration
- TLS certificate automation
- Docker Compose v2 required

**Upgrade Steps:**

1. Update Docker Compose to v2+
2. Backup databases
3. Update repository
4. Initialize Vault for first time
5. Migrate credentials from .env to Vault

**Migration Time:** 30-45 minutes

---

## Security Migration (AppRole & TLS)

This section covers migrating from legacy configurations to modern security features: AppRole authentication and TLS encryption.

### Migration Scenarios

| Scenario | Who | Path | Complexity | Downtime |
|----------|-----|------|------------|----------|
| Fresh Install | New users | Follow [INSTALLATION.md](./INSTALLATION.md) - AppRole enabled by default | N/A | N/A |
| Pre-v1.2 → Current | Users before Nov 2025 | Migrate root token → AppRole | Medium | 10-15 min |
| Adding TLS | Current users | Generate certs, enable dual-mode | Low | 5 min |
| Custom Service | Developers | Create AppRole, policy, init script | Medium | None |

### Root Token → AppRole Migration

**Prerequisites:**

1. ✅ Backup data: `./devstack backup`
2. ✅ Backup Vault: `cp -r ~/.config/vault ~/vault-backup-$(date +%Y%m%d)`
3. ✅ Vault accessible and unsealed
4. ✅ All services healthy

**Step 1: Stop Services**

```bash
./devstack stop
docker ps  # Should be empty or Vault only
```

**Step 2: Enable AppRole in Vault**

```bash
docker compose up -d vault
sleep 10

export VAULT_ADDR=http://localhost:8200
export VAULT_TOKEN=$(cat ~/.config/vault/root-token)
./devstack vault-bootstrap
```

**Expected output:**

```
[✓] AppRole enabled
[✓] Policy created: postgres-policy, mysql-policy, ...
[✓] AppRole created: postgres, mysql, mongodb, redis, rabbitmq, forgejo, reference-api
[✓] Credentials saved: ~/.config/vault/approles/*/
```

**Step 3: Verify AppRole Credentials**

```bash
ls -la ~/.config/vault/approles/
# Should show: postgres, mysql, mongodb, redis, rabbitmq, forgejo, reference-api, management

# Test authentication
ROLE_ID=$(cat ~/.config/vault/approles/postgres/role-id)
SECRET_ID=$(cat ~/.config/vault/approles/postgres/secret-id)
curl -X POST http://localhost:8200/v1/auth/approle/login \
  -d "{\"role_id\":\"$ROLE_ID\",\"secret_id\":\"$SECRET_ID\"}" | jq
```

**Step 4: Restart Services**

```bash
./devstack start --profile standard

# Verify AppRole in use
docker inspect dev-postgres | grep VAULT_APPROLE_DIR
# Should show: /vault-approles/postgres
```

**Step 5: Validate**

```bash
./tests/test-approle-security.sh
# Should show: 32/32 tests passed
```

### Enabling TLS (Dual-Mode)

```bash
# 1. Generate certificates
export VAULT_ADDR=http://localhost:8200
export VAULT_TOKEN=$(cat ~/.config/vault/root-token)
./scripts/generate-certificates.sh

# 2. Restart services (certs auto-mounted)
docker compose restart postgres mysql mongodb redis-1 redis-2 redis-3 rabbitmq

# 3. Verify TLS enabled
docker exec dev-postgres psql -U devuser -d devdb -c "SHOW ssl;"
# Should show: on
```

**Note:** Dual-mode accepts both TLS and non-TLS connections.

### TLS-Only Mode (Production)

**PostgreSQL:**

```bash
docker exec dev-postgres bash -c 'echo "hostssl all all 0.0.0.0/0 scram-sha-256" >> /var/lib/postgresql/data/pg_hba.conf'
docker compose restart postgres
```

**MySQL:**

```bash
docker exec dev-mysql bash -c 'echo "require_secure_transport = ON" >> /etc/mysql/conf.d/tls.cnf'
docker compose restart mysql
```

### Adding AppRole to Custom Services

**1. Create Vault Policy**

```bash
cat > configs/vault/policies/myservice-policy.hcl <<'EOF'
path "secret/data/myservice" {
  capabilities = ["read"]
}
EOF
vault policy write myservice-policy configs/vault/policies/myservice-policy.hcl
```

**2. Create AppRole**

```bash
vault write auth/approle/role/myservice \
  token_ttl=1h token_max_ttl=4h policies=myservice-policy

mkdir -p ~/.config/vault/approles/myservice
vault read -field=role_id auth/approle/role/myservice/role-id > \
  ~/.config/vault/approles/myservice/role-id
vault write -field=secret_id -f auth/approle/role/myservice/secret-id > \
  ~/.config/vault/approles/myservice/secret-id
chmod 600 ~/.config/vault/approles/myservice/secret-id
```

**3. Create init-approle.sh Script**

```bash
cp configs/postgres/scripts/init-approle.sh configs/myservice/scripts/init-approle.sh
# Modify SERVICE_NAME and paths for your service
chmod +x configs/myservice/scripts/init-approle.sh
```

**4. Update docker-compose.yml**

```yaml
myservice:
  entrypoint: ["/init/init-approle.sh"]
  environment:
    VAULT_ADDR: ${VAULT_ADDR:-http://vault:8200}
    VAULT_APPROLE_DIR: /vault-approles/myservice
  volumes:
    - ./configs/myservice/scripts/init-approle.sh:/init/init-approle.sh:ro
    - ${HOME}/.config/vault/approles/myservice:/vault-approles/myservice:ro
  networks:
    vault-network:
```

### Security Migration Rollback

**Rollback AppRole → Root Token:**

```bash
# 1. Restore docker-compose.yml backup
cp docker-compose.yml.backup docker-compose.yml

# 2. Restart with VAULT_TOKEN
export VAULT_TOKEN=$(cat ~/.config/vault/root-token)
VAULT_TOKEN="$VAULT_TOKEN" ./devstack restart
```

**Rollback TLS → Non-TLS:**

```bash
# Remove SSL requirements from service configs
docker compose restart postgres mysql mongodb
```

---

## Service Version Upgrades

### PostgreSQL Upgrades

#### PostgreSQL 16 → PostgreSQL 18 (v1.3.0)

**Changes:**

- New statistics views (`pg_stat_io`, `pg_stat_wal`)
- Removed `pg_stat_bgwriter` (replaced with compatibility view)
- Enhanced monitoring capabilities

**Upgrade Procedure:**

1. **Backup PostgreSQL Data**

   ```bash
   ./devstack backup

   # Or manually
   docker exec dev-postgres pg_dumpall -U dev_admin > backup-pg16.sql
   ```

2. **Stop PostgreSQL**

   ```bash
   docker compose stop postgres pgbouncer forgejo
   ```

3. **Update docker-compose.yml**

   ```yaml
   postgres:
     image: postgres:18  # Was: postgres:16
   ```

4. **Remove Old Volume** (if clean upgrade desired)

   ```bash
   # WARNING: This deletes all data! Backup first!
   docker volume rm devstack-core_postgres_data
   ```

5. **Start PostgreSQL 18**

   ```bash
   docker compose up -d postgres
   ```

6. **Restore Data**

   ```bash
   # If using clean volume
   docker exec -i dev-postgres psql -U dev_admin < backup-pg16.sql

   # Or use automated restore
   ./devstack restore 20250118_143022
   ```

7. **Create and Verify the Compatibility View**

   A new volume gets the view on its first start; the first command creates it in a volume that was kept.

   ```bash
   docker exec dev-postgres psql -U dev_admin -d dev_database \
     -f /docker-entrypoint-initdb.d/01-pg18-compatibility.sql

   docker exec dev-postgres psql -U dev_admin -d dev_database \
     -c "SELECT * FROM compat.pg_stat_bgwriter LIMIT 1;"
   ```

8. **Restart Dependent Services**

   ```bash
   docker compose up -d pgbouncer forgejo
   ```

**In-Place Upgrade** (preserve data):

```bash
# 1. Stop services
docker compose stop postgres pgbouncer forgejo

# 2. Backup volume
docker run --rm -v devstack-core_postgres_data:/data \
  -v $(pwd):/backup alpine tar czf /backup/postgres-data-backup.tar.gz /data

# 3. Run pg_upgrade (advanced - requires careful planning)
# See: https://www.postgresql.org/docs/18/pgupgrade.html

# 4. Update image and restart
docker compose up -d postgres
```

**Rollback Procedure:**

```bash
# Restore from backup
docker compose down postgres
docker volume rm devstack-core_postgres_data
docker compose up -d postgres
docker exec -i dev-postgres psql -U dev_admin < backup-pg16.sql
```

**Time Estimate:** 10-15 minutes (dump/restore), 30-60 minutes (in-place upgrade)

---

#### PostgreSQL 18 → PostgreSQL 19 (future)

**Preparation Steps:**

1. Review PostgreSQL 19 release notes
2. Test migration in separate environment
3. Update compatibility views if needed
4. Follow same backup/restore procedure

---

### MySQL Upgrades

#### MySQL 8.0 → MySQL 8.4

MySQL 8.0 gets no more updates; 8.0.46 is its last image. 8.4 is the next series with long-term support.

**Changes:**

- `mysql_native_password` is off. Accounts that still use it cannot log in. The accounts from Vault use `caching_sha2_password` already, so this only concerns accounts you created yourself
- `mysqlpump`, `mysql_upgrade` and `SHOW MASTER STATUS` are gone. The server upgrades its tables itself, and `SHOW BINARY LOG STATUS` replaces the last one
- A foreign key must refer to a primary or unique key
- 8.4 changes the data for good: 8.0 cannot read it afterwards

A `mysql_data` volume from 8.0 is therefore never upgraded by accident. MySQL 8.4 refuses to start on it, changes nothing, and names the script below in `./devstack logs mysql`. A new installation needs no upgrade.

**Upgrade Procedure:**

1. **Update the repository while the services run**, and do not restart them yet

   ```bash
   ./devstack status
   git pull
   ```

2. **Look for problems** (starts MySQL 8.0 on your data, changes nothing)

   ```bash
   bash scripts/upgrade-mysql.sh check
   ```

3. **Upgrade**

   ```bash
   bash scripts/upgrade-mysql.sh upgrade
   ```

   The script makes a backup with `./devstack backup` and refuses to go on unless `./devstack verify` calls it complete and MySQL is in it. It then stops MySQL, copies the volume to `<project>_mysql_data_8_0`, and starts 8.4. The copy needs as much free disk space as the data. To leave out a service that does not run, add for example `--skip mongodb`.

4. **Restart everything**, for example with `./devstack start --profile standard`

5. **Delete the copy** when you are sure that you do not want to go back. The script prints the command.

**Rollback:**

```bash
bash scripts/upgrade-mysql.sh rollback
```

This puts the copy back and starts MySQL 8.0. Everything written to MySQL since the upgrade is lost. To stay on 8.0, add this line to `.env`, and remove it before you try the upgrade again:

```bash
COMPOSE_FILE=docker-compose.yml:configs/mysql/compose-8.0.yml
```

A rollback works once for each upgrade. The script refuses a second one, because it would delete what was written to 8.0 since the first.

**If the upgrade fails or is interrupted:** run the rollback, then try the upgrade again. The script copied the volume and compared the copy before 8.4 touched the data, so nothing from before the upgrade is lost.

- If only the script was interrupted, for example by a closed terminal, MySQL 8.4 may be running well. It also finishes an interrupted upgrade by itself on its next start. Look with `./devstack status` before you go back
- If the rollback says that the copy was interrupted, 8.4 was never started. Upgrade again; the script replaces that copy
- If the rollback itself is interrupted, run it again. No MySQL starts on the data until the rollback has finished
- If the rollback says that the data is back but MySQL 8.0 does not answer, the rollback is done. Start 8.0 with `bash scripts/upgrade-mysql.sh check` when the cause is gone

**If the script says that it cannot know which data you need:** MySQL has data in use, and there is also a copy from an earlier upgrade that may hold other data. This happens when you went on with 8.0 after an upgrade that stopped early, or when the volume of MySQL was removed and created anew. Look at the data in use first; if it is from 8.0, add the `COMPOSE_FILE` line above to `.env` and start MySQL.

- To keep the data in use, make a backup with `./devstack backup`, check it with `./devstack verify`, and only then remove the volume that ends in `_mysql_data_8_0`
- To get the copy back instead, make a backup in the same way, remove the container with `docker rm -f dev-mysql` and the volume that ends in `_mysql_data`, and run the rollback

**If the script says that it did not make the volume:** a volume that ends in `_mysql_data_8_0` exists, but not from this script. Look at what it holds and save what you need. The script needs that name, so remove the volume before you upgrade.

**If the first start of a new installation was interrupted:** MySQL 8.4 calls the unfinished data "most likely from 8.0". If this installation never had MySQL data, remove the container with `docker rm -f dev-mysql` and the volume that ends in `_mysql_data`, and start again.

**Instead of the script:** `./devstack restore` also loads a backup of 8.0 into a new, empty 8.4, and upgrades the system tables in it. A backup of 8.4 cannot be restored into 8.0.

---

### Redis Upgrades

#### Redis 7.2 → Redis 7.4

**Changes:**

- Cluster improvements
- Performance enhancements
- New commands and features

**Upgrade Procedure:**

1. **Backup Redis Data**

   ```bash
   # For each node
   for i in 1 2 3; do
     docker exec dev-redis-$i redis-cli -a $REDIS_PASSWORD --rdb /data/dump-backup.rdb
     docker cp dev-redis-$i:/data/dump-backup.rdb redis-$i-backup.rdb
   done
   ```

2. **Update Image** (rolling upgrade for zero downtime)

   ```bash
   # Node by node
   docker compose stop redis-1
   # Update docker-compose.yml: redis:7.4-alpine
   docker compose up -d redis-1

   # Wait for rejoin
   docker exec dev-redis-1 redis-cli -a $REDIS_PASSWORD cluster info

   # Repeat for redis-2, redis-3
   ```

3. **Verify Cluster Health**

   ```bash
   docker exec dev-redis-1 redis-cli --cluster check 172.20.2.13:6379 -a $REDIS_PASSWORD
   ```

**Full Cluster Restart** (simpler but brief downtime):

```bash
docker compose stop redis-1 redis-2 redis-3
# Update all images
docker compose up -d redis-1 redis-2 redis-3
./devstack redis-cluster-init  # Re-initialize if needed
```

**Time Estimate:** 5-10 minutes (rolling), 2-3 minutes (full restart)

---

### MongoDB Upgrades

#### MongoDB 7.0 → MongoDB 7.2

**Upgrade Procedure:**

1. **Backup MongoDB**

   ```bash
   docker exec dev-mongodb mongodump --username dev_admin \
     --password $(./devstack vault-show-password mongodb) \
     --authenticationDatabase admin --out /backup

   docker cp dev-mongodb:/backup ./mongodb-backup
   ```

2. **Check Feature Compatibility Version**

   ```bash
   docker exec dev-mongodb mongosh --username dev_admin \
     --password $(./devstack vault-show-password mongodb) \
     --eval "db.adminCommand({getParameter: 1, featureCompatibilityVersion: 1})"
   ```

3. **Stop MongoDB**

   ```bash
   docker compose stop mongodb
   ```

4. **Update Image**

   ```yaml
   mongodb:
     image: mongo:7.2  # Was: mongo:7.0
   ```

5. **Start MongoDB**

   ```bash
   docker compose up -d mongodb
   ```

6. **Set Feature Compatibility Version**

   ```bash
   docker exec dev-mongodb mongosh --username dev_admin \
     --password $(./devstack vault-show-password mongodb) \
     --eval "db.adminCommand({setFeatureCompatibilityVersion: '7.2'})"
   ```

**Time Estimate:** 10-15 minutes

---

### RabbitMQ Upgrades

#### RabbitMQ 3.12 → RabbitMQ 3.13

**Upgrade Procedure:**

1. **Backup Definitions**

   ```bash
   curl -u dev_admin:$RABBITMQ_PASSWORD \
     http://localhost:15672/api/definitions > rabbitmq-definitions.json
   ```

2. **Stop RabbitMQ**

   ```bash
   docker compose stop rabbitmq
   ```

3. **Update Image**

   ```yaml
   rabbitmq:
     image: rabbitmq:3.13-management-alpine
   ```

4. **Start RabbitMQ**

   ```bash
   docker compose up -d rabbitmq
   ```

5. **Verify Version**

   ```bash
   docker exec dev-rabbitmq rabbitmqctl version
   ```

6. **Restore Definitions** (if needed)

   ```bash
   curl -u dev_admin:$RABBITMQ_PASSWORD -H "Content-Type: application/json" \
     -X POST -d @rabbitmq-definitions.json http://localhost:15672/api/definitions
   ```

**Time Estimate:** 5-10 minutes

### Vault Upgrades

#### Vault 1.21 → Vault 2.2

**Changes:**

- The 2.x images run Vault as the unprivileged `vault` user and ship without `setcap`, so the server no longer gets `IPC_LOCK`. `configs/vault/vault.hcl` sets `disable_mlock = true`, as HashiCorp recommends for these images; keep swap disabled or encrypted on the Docker host.
- The container still starts as root, only to chown the data volume and to run `vault-auto-unseal.sh`, which reads the 0600 keys file in `~/.config/vault`. The entrypoint then starts the server as `vault`.
- Vault 2.x reads the 1.21 file storage as it is and records the new version on first unseal. There is no way back to 1.21 on the same data, so take the backup first.

**Upgrade Procedure:**

1. **Backup** the `vault_data` volume and `~/.config/vault` (keys, root token, AppRole credentials, certificates).

   ```bash
   docker compose stop vault
   docker run --rm -v "$(docker volume ls -q | grep '_vault_data$')":/data -v "$PWD":/backup \
     alpine tar czf /backup/vault-data-backup.tgz -C /data .
   cp -r ~/.config/vault ~/vault-backup-$(date +%Y%m%d)
   ```

2. **Update and restart:** `docker compose up -d vault`. The auto-unseal script unseals it as before; `docker logs dev-vault` ends with `Vault unsealed successfully`.

3. **Verify** that services still authenticate: `./devstack vault-status`, then restart one AppRole service (for example `docker compose restart postgres`) and check that it becomes healthy.

**Time Estimate:** 5 minutes

### Forgejo Upgrades

#### Forgejo 1.21 → Forgejo 17

**Changes:**

- Forgejo migrates its database on the first start of the new version. This is one-way.
- The image's `s6-svscan` moved from `/bin` to `/usr/bin`; `configs/forgejo/Dockerfile` no longer names it and lets the image's entrypoint start it.

**Upgrade Procedure:**

1. **Backup** the `forgejo` PostgreSQL database and the `forgejo_data` volume.

   ```bash
   docker compose stop forgejo
   docker exec dev-postgres pg_dump -U dev_admin -Fc forgejo > forgejo-db-backup.dump
   docker run --rm -v "$(docker volume ls -q | grep '_forgejo_data$')":/data -v "$PWD":/backup \
     alpine tar czf /backup/forgejo-data-backup.tgz -C /data .
   ```

2. **Rebuild and start:** `docker compose up -d --build forgejo`, then wait for it to report healthy.

3. **Verify:** `docker exec -u git dev-forgejo forgejo doctor check --all` reports every check `OK`. On a database first created by 1.21, the startup log may warn that two `package_cleanup_rule` columns are BIGINT where Forgejo now expects INTEGER; Forgejo runs with that.

**Time Estimate:** 5-10 minutes

---

## Profile Migration

### Migrating Between Profiles

#### From No Profile → Minimal Profile

**Scenario:** First-time v1.3.0 setup

```bash
# Start minimal services only
./devstack start --profile minimal

# Initialize Vault
./devstack vault-init
./devstack vault-bootstrap

# Initialize Forgejo
./devstack forgejo-init
```

**What's Included:** Vault, PostgreSQL, PgBouncer, Forgejo, Redis (standalone)

**What's Excluded:** MySQL, MongoDB, RabbitMQ, Redis cluster, Observability

---

#### Minimal → Standard Profile

**Scenario:** Need Redis cluster, MySQL, MongoDB, RabbitMQ

**Upgrade Steps:**

1. **Stop Current Services**

   ```bash
   docker compose down
   ```

2. **Start with Standard Profile**

   ```bash
   ./devstack start --profile standard
   ```

3. **Initialize Redis Cluster**

   ```bash
   ./devstack redis-cluster-init
   ```

4. **Verify New Services**

   ```bash
   docker compose ps | grep -E '(mysql|mongodb|rabbitmq|redis-[23])'
   ```

5. **Test Connectivity**

   ```bash
   # MySQL
   mysql -h 127.0.0.1 -u dev_admin -p

   # MongoDB
   mongosh --host localhost --port 27017 -u dev_admin

   # RabbitMQ
   curl http://localhost:15672

   # Redis cluster
   redis-cli -c -h localhost -p 6379 cluster nodes
   ```

**Data Preservation:** PostgreSQL and Forgejo data preserved (volumes persist)

**Time Estimate:** 5-10 minutes

---

#### Standard → Full Profile

**Scenario:** Add observability stack (Prometheus, Grafana, Loki)

**Upgrade Steps:**

1. **Start Full Profile** (keeps existing services running)

   ```bash
   docker compose --profile full up -d
   ```

2. **Verify Observability Services**

   ```bash
   docker compose ps | grep -E '(prometheus|grafana|loki|vector)'
   ```

3. **Access Dashboards**

   ```bash
   # Prometheus
   open http://localhost:9090

   # Grafana (admin/admin)
   open http://localhost:3001

   # Loki (via Grafana)
   # Add Loki data source in Grafana
   ```

4. **Import Grafana Dashboards**

   ```bash
   # Dashboards located in configs/grafana/dashboards/
   # Auto-imported on first start
   ```

**Additional Resources:** +2GB RAM, +2 CPU cores recommended

**Time Estimate:** 5-10 minutes

---

#### Full → Standard Profile (Downgrade)

**Scenario:** Reduce resource usage, remove observability

```bash
# Stop all services
docker compose down

# Remove observability volumes (optional)
docker volume rm devstack-core_prometheus_data
docker volume rm devstack-core_grafana_data
docker volume rm devstack-core_loki_data

# Start with standard profile
docker compose --profile standard up -d
```

**Data Preservation:** Metrics and logs deleted, core data preserved

**Time Estimate:** 3-5 minutes

---

#### Adding Reference Apps to Any Profile

**Scenario:** Learn API patterns alongside existing infrastructure

```bash
# Combine reference profile with standard
./devstack start --profile standard --profile reference

# Or with full
docker compose --profile full --profile reference up -d
```

**Additional Resources:** +1GB RAM, +1 CPU core

**Time Estimate:** 2-5 minutes

---

## Database Migration Procedures

### Migrating PostgreSQL Data Between Versions

**Scenario:** Moving data from old version to new version

**Method 1: pg_dump/pg_restore (Recommended)**

```bash
# 1. Dump from old version
docker exec dev-postgres pg_dump -U dev_admin -F c -f /tmp/backup.dump dev_database

# 2. Copy to host
docker cp dev-postgres:/tmp/backup.dump ./postgres-backup.dump

# 3. Stop services and update version
docker compose down postgres
# Update docker-compose.yml

# 4. Start new version
docker compose up -d postgres

# 5. Restore
docker cp ./postgres-backup.dump dev-postgres:/tmp/backup.dump
docker exec dev-postgres pg_restore -U dev_admin -d dev_database /tmp/backup.dump
```

**Method 2: Logical Replication (Advanced)**

For large databases, use PostgreSQL logical replication for minimal downtime.

---

### Migrating MySQL Data Between Versions

```bash
# Export
docker exec dev-mysql mysqldump -u root -p$MYSQL_ROOT_PASSWORD \
  --all-databases --single-transaction > mysql-backup.sql

# Import to new version
docker exec -i dev-mysql mysql -u root -p$MYSQL_ROOT_PASSWORD < mysql-backup.sql
```

---

### Migrating MongoDB Data Between Versions

```bash
# Export
docker exec dev-mongodb mongodump --username dev_admin \
  --password $MONGODB_PASSWORD --authenticationDatabase admin \
  --out /backup

docker cp dev-mongodb:/backup ./mongodb-backup

# Import to new version
docker cp ./mongodb-backup dev-mongodb:/backup
docker exec dev-mongodb mongorestore --username dev_admin \
  --password $MONGODB_PASSWORD --authenticationDatabase admin \
  /backup
```

---

### Migrating Redis Data Between Versions

**Method 1: RDB Snapshot**

```bash
# Save snapshot
docker exec dev-redis-1 redis-cli -a $REDIS_PASSWORD SAVE

# Copy RDB file
docker cp dev-redis-1:/data/dump.rdb ./redis-backup.rdb

# Restore to new version
docker cp ./redis-backup.rdb dev-redis-1:/data/dump.rdb
docker compose restart redis-1
```

**Method 2: AOF (Append-Only File)**

Redis cluster uses AOF by default - data automatically persisted.

---

## Backward Compatibility

### API Compatibility

**v1.3.0 Compatibility:**

- ✅ Docker Compose v2+ required (not compatible with v1.x)
- ✅ Colima v0.5.0+ recommended
- ✅ macOS 12+ (Apple Silicon)
- ✅ Vault API v1 (stable)
- ❌ Not compatible with v1.1.x `.env` format (migration required)

### Configuration Compatibility

**Breaking Changes in v1.3.0:**

- Profile system requires `--profile` flag (no default profile)
- Network IP ranges changed (172.20.x.x scheme)
- Vault paths restructured (`secret/data/` → `secret/`)

**Maintaining Compatibility:**

```bash
# Old v1.2.x command
./devstack start

# New v1.3.0 command (requires profile)
./devstack start --profile standard
```

### Data Format Compatibility

**Database Schemas:** All versions maintain backward-compatible schemas

**Vault Secret Format:** Compatible across all v1.x versions

---

## Rollback Procedures

### Complete Version Rollback (v1.3 → v1.2)

**Scenario:** Upgrade failed, need to return to previous version

**Steps:**

1. **Stop All Services**

   ```bash
   docker compose down
   ```

2. **Restore Vault Backup**

   ```bash
   rm -rf ~/.config/vault
   cp -r ~/vault-backup-20250118 ~/.config/vault
   ```

3. **Revert Repository**

   ```bash
   cd ~/devstack-core
   git checkout v1.2.9  # Or your previous version
   ```

4. **Start Services (Old Method)**

   ```bash
   ./devstack start  # No profile flag in v1.2
   ```

5. **Restore Database Backups**

   ```bash
   ./devstack restore 20250118_120000  # Pre-upgrade backup
   ```

6. **Verify Services**

   ```bash
   ./devstack health
   docker compose ps
   ```

**Time Estimate:** 15-20 minutes

**Data Loss:** Any changes made after backup creation will be lost

---

### Service-Specific Rollback

**PostgreSQL Version Rollback:**

```bash
docker compose stop postgres pgbouncer forgejo
# Update docker-compose.yml to old version
docker compose up -d postgres
docker exec -i dev-postgres psql -U dev_admin < backup-pg16.sql
docker compose up -d pgbouncer forgejo
```

**Redis Cluster Rollback:**

```bash
docker compose stop redis-1 redis-2 redis-3
# Update to old version
docker compose up -d redis-1 redis-2 redis-3
./devstack redis-cluster-init
```

---

### Profile Rollback (Full → Standard → Minimal)

**No data loss** - simply stop services and restart with lower profile:

```bash
docker compose down
docker compose --profile minimal up -d
```

---

## Post-Upgrade Validation

### Validation Checklist

**1. Service Health**

```bash
# Overall health
./devstack health

# Individual service checks
docker compose ps
docker exec dev-postgres pg_isready
docker exec dev-mysql mysqladmin ping
docker exec dev-redis-1 redis-cli -a $REDIS_PASSWORD ping
```

**2. Vault Integration**

```bash
# Vault status
./devstack vault-status

# Fetch secrets
./devstack vault-show-password postgres
./devstack vault-show-password mysql
./devstack vault-show-password mongodb
./devstack vault-show-password redis-1
./devstack vault-show-password rabbitmq
```

**3. Database Connectivity**

```bash
# PostgreSQL
psql -h localhost -p 5432 -U dev_admin -d dev_database -c "SELECT version();"

# MySQL
mysql -h 127.0.0.1 -u dev_admin -p -e "SELECT VERSION();"

# MongoDB
mongosh --host localhost --port 27017 -u dev_admin -e "db.version()"
```

**4. Redis Cluster**

```bash
# Cluster status
docker exec dev-redis-1 redis-cli -a $REDIS_PASSWORD cluster info

# Slot coverage
docker exec dev-redis-1 redis-cli --cluster check 172.20.2.13:6379 -a $REDIS_PASSWORD

# Test operations
redis-cli -c -a $REDIS_PASSWORD SET test:key "hello"
redis-cli -c -a $REDIS_PASSWORD GET test:key
```

**5. Network Connectivity**

```bash
# Service-to-service communication
docker exec dev-reference-api curl -s http://postgres:5432 || echo "Connection works"
docker exec dev-reference-api curl -s http://redis-1:6379 || echo "Connection works"
```

**6. Observability Stack** (if full profile)

```bash
# Prometheus targets
curl -s http://localhost:9090/api/v1/targets | jq '.data.activeTargets[].health'

# Grafana health
curl -s http://localhost:3001/api/health | jq .

# Loki ready
curl -s http://localhost:3100/ready
```

**7. Reference APIs** (if reference profile)

```bash
# Health checks
curl http://localhost:8000/health  # Python FastAPI
curl http://localhost:8001/health  # Python API-first
curl http://localhost:8002/health  # Go
curl http://localhost:8003/health  # Node.js
curl http://localhost:8004/health  # Rust
```

**8. TLS Certificates** (if TLS enabled)

```bash
# Check certificate validity
ls -la ~/.config/vault/certs/postgres/
openssl x509 -in ~/.config/vault/certs/postgres/postgres.crt -text -noout | grep "Not After"
```

---

### Automated Validation Script

```bash
#!/bin/bash
# post-upgrade-validation.sh

echo "Running post-upgrade validation..."

# 1. Service health
./devstack health || exit 1

# 2. Vault status
./devstack vault-status || exit 1

# 3. Database connectivity
psql -h localhost -p 5432 -U dev_admin -d dev_database -c "SELECT 1;" || exit 1
mysql -h 127.0.0.1 -u dev_admin -p$(./devstack vault-show-password mysql) -e "SELECT 1;" || exit 1

# 4. Redis cluster
docker exec dev-redis-1 redis-cli -a $REDIS_PASSWORD cluster info | grep "cluster_state:ok" || exit 1

# 5. Run test suite
cd ~/devstack-core/tests
./run-all-tests.sh || exit 1

echo "✅ All validation checks passed!"
```

---

## Troubleshooting Common Issues

### Issue: Services Won't Start After Upgrade

**Symptoms:**

- Docker containers exit immediately
- Health checks failing
- "Connection refused" errors

**Solutions:**

1. **Check Docker Compose Version**

   ```bash
   docker compose version
   # Must be v2.0+
   ```

2. **Clear Old Containers**

   ```bash
   docker compose down --remove-orphans
   docker system prune -f
   ```

3. **Reset Networks**

   ```bash
   docker network prune -f
   docker compose up -d
   ```

4. **Check Resource Limits**

   ```bash
   colima status
   # Ensure adequate CPU/memory allocated
   ```

---

### Issue: Vault Won't Unseal

**Symptoms:**

- Services waiting for Vault
- "Vault is sealed" errors

**Solutions:**

1. **Verify Unseal Keys**

   ```bash
   ls -la ~/.config/vault/keys.json
   cat ~/.config/vault/keys.json | jq '.unseal_keys_b64'
   ```

2. **Manual Unseal**

   ```bash
   export VAULT_ADDR=http://localhost:8200
   vault operator unseal <key1>
   vault operator unseal <key2>
   vault operator unseal <key3>
   ```

3. **Check Auto-Unseal Script**

   ```bash
   docker exec dev-vault ps aux | grep unseal
   docker logs dev-vault | grep -i unseal
   ```

---

### Issue: Redis Cluster Not Forming

**Symptoms:**

- Cluster state: fail
- CLUSTERDOWN errors

**Solutions:**

1. **Re-initialize Cluster**

   ```bash
   ./devstack redis-cluster-init
   ```

2. **Manual Cluster Creation**

   ```bash
   docker exec dev-redis-1 redis-cli --cluster create \
     172.20.2.13:6379 172.20.2.16:6379 172.20.2.17:6379 \
     --cluster-yes -a $REDIS_PASSWORD
   ```

3. **Check Node Connectivity**

   ```bash
   for i in 1 2 3; do
     docker exec dev-redis-$i redis-cli -a $REDIS_PASSWORD ping
   done
   ```

---

### Issue: Database Migration Failed

**Symptoms:**

- Data missing after upgrade
- Schema version mismatch errors

**Solutions:**

1. **Restore from Backup**

   ```bash
   ./devstack restore <timestamp>
   ```

2. **Check Backup Integrity**

   ```bash
   # PostgreSQL
   pg_restore --list backup.dump

   # MySQL
   head -50 backup.sql
   ```

3. **Manual Migration**

   ```bash
   # Review migration scripts
   ls configs/postgres/*.sql

   # Apply manually if needed
   psql -h localhost -U dev_admin -d dev_database -f migration.sql
   ```

---

### Issue: Profile Not Starting Correctly

**Symptoms:**

- Wrong services running
- Missing expected services

**Solutions:**

1. **Verify Profile Flag**

   ```bash
   docker compose --profile standard config
   # Shows expanded configuration
   ```

2. **Check Service Profiles**

   ```bash
   grep -A 1 "profiles:" docker-compose.yml | head -20
   ```

3. **Explicit Profile Start**

   ```bash
   docker compose down
   docker compose --profile standard up -d
   ```

---

### Issue: Performance Degradation After Upgrade

**Symptoms:**

- Slow queries
- High CPU usage
- Memory pressure

**Solutions:**

1. **Review Resource Allocation**

   ```bash
   docker stats
   colima status
   ```

2. **Adjust Profile**

   ```bash
   # Downgrade from full to standard if needed
   docker compose down
   docker compose --profile standard up -d
   ```

3. **Optimize Database Settings**

   ```bash
   # PostgreSQL
   docker exec dev-postgres psql -U dev_admin -c "VACUUM ANALYZE;"

   # MySQL
   docker exec dev-mysql mysql -u root -p -e "OPTIMIZE TABLE tablename;"
   ```

---

## Related Documentation

- [DISASTER_RECOVERY.md](./DISASTER_RECOVERY.md) - Complete environment recovery
- [ROLLBACK_PROCEDURES.md](./ROLLBACK_PROCEDURES.md) - Detailed rollback steps
- [SERVICE_PROFILES.md](./SERVICE_PROFILES.md) - Profile system documentation
- [INSTALLATION.md](./INSTALLATION.md) - Fresh installation guide
- [TROUBLESHOOTING.md](./TROUBLESHOOTING.md) - General troubleshooting

---

## FAQ

### Version Upgrades

**Q: Can I skip versions (e.g., v1.1 → v1.3)?**
A: Not recommended. Upgrade sequentially to ensure all migrations run correctly.

**Q: How long do upgrades take?**
A: Typically 15-30 minutes depending on database size and target version.

### AppRole & TLS

**Q: Do I need to migrate all services at once?**
A: No. All services already use AppRole in DevStack Core v1.3.0+. Migration is only needed if upgrading from an older version.

**Q: Will migration cause data loss?**
A: No. Migration only changes authentication method, not data storage. However, always backup before migration.

**Q: Can I use AppRole and root token simultaneously?**
A: Yes. Core services use AppRole, infrastructure management uses root token. Both work together.

**Q: Is TLS required?**
A: No. TLS is optional. Services run in dual-mode (accept both TLS and non-TLS).

**Q: How do I check if AppRole is working?**
A: Run `./tests/test-approle-security.sh` - all 32 tests should pass.

**Q: What happens when service token expires (1h TTL)?**
A: Restart the service to get a new token: `docker compose restart <service>`

**Q: Can I change token TTL?**
A: Yes. Update AppRole: `vault write auth/approle/role/postgres token_ttl=2h token_max_ttl=8h`

**Q: Where are AppRole credentials stored?**
A: `~/.config/vault/approles/<service>/role-id` and `secret-id`

### Profiles

**Q: What's the difference between profiles?**
A: Minimal (5 services, 2GB), Standard (10 services, 4GB), Full (18 services, 6GB). See [SERVICE_PROFILES.md](./SERVICE_PROFILES.md).

**Q: Can I switch profiles without data loss?**
A: Yes. Profile changes only affect which services run, not stored data.

---

## Need Help?

- Check [TROUBLESHOOTING.md](./TROUBLESHOOTING.md) for common issues
- Review [GitHub Issues](https://github.com/NormB/devstack-core/issues)
- Consult service-specific documentation in `docs/`
