-- Forgejo's database (FORGEJO__database__NAME in docker-compose.yml).
-- Runs once, on the first start against an empty data volume, as the
-- Vault-provided superuser (secret/postgres user), which then owns it.
CREATE DATABASE forgejo;
