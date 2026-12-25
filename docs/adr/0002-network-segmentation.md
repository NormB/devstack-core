# ADR-0002: Four-Tier Network Segmentation

## Status

Accepted

## Date

2025-11-19 (in place at the first public commit; recorded retroactively)

## Context

DevStack Core runs many services with different trust levels. On a single network every container can reach every other one, which:

1. Increases the blast radius if one container is compromised
2. Makes data flow harder to reason about
3. Doesn't reflect production network architectures

## Decision

We split the stack into four Docker bridge networks, each with a fixed subnet:

| Network | Bridge | Subnet | Purpose |
| --- | --- | --- | --- |
| vault-network | br-vault | 172.20.1.0/24 | Access to Vault |
| data-network | br-data | 172.20.2.0/24 | Datastores and the clients that need them |
| app-network | br-app | 172.20.3.0/24 | User-facing applications |
| observability-network | br-obs | 172.20.4.0/24 | Metrics, logs and dashboards |

### Membership Rules

- A service joins `vault-network` only if it reads credentials or certificates from Vault. Vault itself is on no other network.
- PostgreSQL, MySQL, MongoDB, the Redis nodes and RabbitMQ sit on `data-network` (plus `vault-network`) and are not on `app-network`.
- PgBouncer, Forgejo and the reference APIs bridge `data-network` and `app-network`.
- Grafana, Loki and cAdvisor sit only on `observability-network`. Prometheus also joins `data-network` and `app-network` to scrape; the Redis exporters and Vector join `data-network` and `vault-network`.
- Every service has a static IPv4 address on each network it joins.

`docker-compose.yml` is the source of truth for membership; `docs/NETWORK_SEGMENTATION.md` describes it in full.

## Consequences

### Positive

- Datastores are not reachable from Grafana, Loki or cAdvisor, and Vault is reachable only by services that need it
- Clear, auditable boundaries that resemble production tiers
- Static addresses make firewall rules and troubleshooting predictable

### Negative

- More complex `docker-compose.yml`: each service lists every network it needs
- Adding a service means deciding its network membership up front
- Network problems take longer to debug

### Neutral

- Containers on the same network (for example, the reference APIs on `app-network`) can still reach each other
- The networks are not `internal`, so containers keep outbound internet access

## Alternatives Considered

### Alternative 1: Single Default Network

All services on one Docker bridge network.

**Rejected because:**

- No isolation between tiers
- Any container can reach any other container
- Doesn't prepare developers for production patterns

### Alternative 2: Two Networks (Internal/External)

Simple split between internal and external services.

**Rejected because:**

- Insufficient granularity for security policies
- Datastores and applications share a network
- Observability is mixed into the application tier

## References

- [Docker Networking](https://docs.docker.com/engine/network/)
- [docs/NETWORK_SEGMENTATION.md](../NETWORK_SEGMENTATION.md)
- [NIST SP 800-125B: Secure Virtual Network Configuration](https://csrc.nist.gov/pubs/sp/800/125/b/final)
