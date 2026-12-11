# ADR-0003: Profile-Based Service Deployment

## Status

Accepted

## Date

2025-11-19 (in place at the first public commit; recorded retroactively)

## Context

DevStack Core defines more than 20 services in `docker-compose.yml`, but few developers need all of them at once. Running everything is expensive on a laptop (`profiles.yaml` lists 12GB as the minimum RAM for the `full` profile), while someone who only needs Git and a database can get by with far less.

We needed a way to run subsets of services based on use case.

## Decision

We use Docker Compose profiles, with three nested tiers and one add-on:

| Profile | RAM estimate | Services | Use case |
| --- | --- | --- | --- |
| minimal | ~2GB | Vault, PostgreSQL, PgBouncer, Forgejo, Redis-1 | Essential dev + Git |
| standard | ~4GB | minimal + MySQL, MongoDB, RabbitMQ, Redis-2/3 (cluster) | Full dev stack (CLI default) |
| full | ~6GB | standard + Prometheus, Grafana, Loki, Vector, cAdvisor, Redis exporters | Complete with observability |
| reference | +1GB | The five reference APIs | Combine with any tier |

Vault has no `profiles:` key, so Compose starts it with every profile. RAM estimates come from `profiles.yaml`.

### Implementation

```yaml
services:
  vault:
    # no profiles: always started

  postgres:
    profiles: ["minimal", "standard", "full"]

  mysql:
    profiles: ["standard", "full"]

  prometheus:
    profiles: ["full"]

  rust-api:
    profiles: ["reference"]
```

Each profile can also have an environment file in `configs/profiles/<profile>.env`, which `./devstack start` merges into the environment (for example, enabling Redis cluster mode for `standard`).

## Consequences

### Positive

- Developers choose how much of the stack (and RAM) to run
- Faster startup for minimal workflows
- CI can check each profile's service list with `docker compose --profile <name> config --services`
- New tiers or add-ons are a matter of adding a profile name

### Negative

- More complex `docker-compose.yml`
- Profile membership lives in two places (`docker-compose.yml` and `profiles.yaml`) that must be kept in sync
- Running `docker compose` directly without `--profile` starts only Vault

### Neutral

- Profile selection via CLI: `./devstack start --profile standard --profile reference`
- `profiles.yaml` documents each profile's services and resource estimates for the CLI

## Alternatives Considered

### Alternative 1: Separate docker-compose Files

Different compose files for each tier (docker-compose.minimal.yml, etc.).

**Rejected because:**

- Duplication of service definitions
- Hard to keep consistent
- Confusing which file to use

### Alternative 2: Comment/Uncomment Services

Users manually comment out services they don't need.

**Rejected because:**

- Error-prone
- No standardization
- Hard to switch between configurations

### Alternative 3: External Orchestration (Tilt, Skaffold)

Use Kubernetes-focused dev tools.

**Rejected because:**

- Adds complexity for simple use cases
- Requires Kubernetes knowledge
- Overkill for local Docker Compose

## References

- [Docker Compose Profiles](https://docs.docker.com/compose/how-tos/profiles/)
- [docs/SERVICE_PROFILES.md](../SERVICE_PROFILES.md)
- [profiles.yaml](../../profiles.yaml)
