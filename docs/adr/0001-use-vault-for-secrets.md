# ADR-0001: Use HashiCorp Vault for Secrets Management

## Status

Accepted

## Date

2025-11-19 (in place at the first public commit; recorded retroactively)

## Context

DevStack Core needs one place to keep secrets (database passwords, API keys, TLS certificates) for many services. The options considered were:

1. Environment variables in `.env` files
2. Docker secrets
3. HashiCorp Vault
4. AWS Secrets Manager / Azure Key Vault (cloud-specific)

Key requirements:

- No hardcoded secrets in configuration files
- TLS certificates issued from a local CA (PKI)
- Per-service, least-privilege access to secrets
- Works locally without cloud dependencies

## Decision

We use HashiCorp Vault (`hashicorp/vault:2.2` in `docker-compose.yml`) as the single secrets store. Services authenticate with AppRole.

### Implementation Details

1. **AppRole authentication**: each service gets its own role-id and secret-id (`scripts/vault-approle-bootstrap.sh`), mounted read-only from `~/.config/vault/approles/<service>/`.
2. **Static credentials in KV v2**: `./devstack vault-bootstrap` generates service passwords once and stores them at `secret/<service>`; services read them at startup.
3. **PKI**: a Root CA (`pki`) signs an Intermediate CA (`pki_int`), which issues one-year service certificates.
4. **Unsealing**: `configs/vault/scripts/vault-auto-unseal.sh` applies 3 of the 5 Shamir unseal keys from `~/.config/vault/keys.json` when Vault starts sealed.
5. **Token TTL**: AppRole tokens last 1 hour (24-hour max TTL).

## Consequences

### Positive

- No secrets in `docker-compose.yml` or the config files
- One authentication pattern for every service
- TLS certificates come from Vault's PKI instead of hand-made certs
- The same AppRole/PKI patterns carry over to non-local deployments

### Negative

- More moving parts in service startup: each service starts through an `init.sh` / `init-approle.sh` wrapper
- Vault must be up and unsealed before any other service can start
- Learning curve for developers new to Vault
- Losing `~/.config/vault/` loses every credential and the CA

### Neutral

- Vault data persists in the `vault_data` Docker volume
- The root token is kept in `~/.config/vault/root-token` and is used by the management CLI (a deliberate dev-only shortcut)
- No Vault audit device is enabled by default

## Alternatives Considered

### Alternative 1: Environment Variables Only

Simple `.env` files with all secrets.

**Rejected because:**

- Secrets in plain text on disk
- No per-service access control
- Manual TLS certificate management

### Alternative 2: Docker Secrets

Docker Swarm secrets mounted as files.

**Rejected because:**

- Requires Swarm mode (not suitable for local Colima)
- No PKI capabilities

### Alternative 3: Cloud Secrets Managers

AWS Secrets Manager, Azure Key Vault, or GCP Secret Manager.

**Rejected because:**

- Adds a cloud dependency to a local development stack
- Requires cloud credentials for local development
- Cost for each developer

## References

- [HashiCorp Vault Documentation](https://developer.hashicorp.com/vault/docs)
- [AppRole Auth Method](https://developer.hashicorp.com/vault/docs/auth/approle)
- [Vault PKI Engine](https://developer.hashicorp.com/vault/docs/secrets/pki)
- [docs/VAULT.md](../VAULT.md)
