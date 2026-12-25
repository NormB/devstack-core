# Architecture Decision Records (ADRs)

This directory contains Architecture Decision Records for DevStack Core.

## What is an ADR?

An ADR is a short document that captures an important architectural decision, together with its context and consequences.

## ADR Index

| ADR | Title | Status | Date |
| --- | --- | --- | --- |
| [0000](0000-template.md) | Template | - | - |
| [0001](0001-use-vault-for-secrets.md) | Use HashiCorp Vault for Secrets Management | Accepted | 2025-11-19 |
| [0002](0002-network-segmentation.md) | Four-Tier Network Segmentation | Accepted | 2025-11-19 |
| [0003](0003-profile-based-deployment.md) | Profile-Based Service Deployment | Accepted | 2025-11-19 |

ADRs 0001-0003 were written after the fact: they record decisions that were already in place at the first public commit.

## Creating a New ADR

1. Copy the template:

   ```bash
   cp docs/adr/0000-template.md docs/adr/00XX-title.md
   ```

2. Fill in the sections:
   - **Status**: Start with "Proposed"
   - **Context**: Why is this decision needed?
   - **Decision**: What did we decide?
   - **Consequences**: What are the trade-offs?
   - **Alternatives**: What else was considered?

3. Add it to the index above and open a PR for review.

4. Once accepted, update the status to "Accepted".

## ADR Lifecycle

```text
Proposed → Accepted → [Deprecated | Superseded]
```

- **Proposed**: Under discussion
- **Accepted**: Decision made and implemented
- **Deprecated**: No longer relevant
- **Superseded**: Replaced by a newer ADR

## References

- [Michael Nygard's ADR Article](https://cognitect.com/blog/2011/11/15/documenting-architecture-decisions)
- [ADR GitHub Organization](https://adr.github.io/)
