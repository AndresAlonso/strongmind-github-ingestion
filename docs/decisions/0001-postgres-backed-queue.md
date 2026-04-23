# ADR 0001: PostgreSQL-Backed Queue Instead Of Sidekiq

Date: 2026-04-22
Status: Accepted

## Context

This take-home needs durable background work for actor enrichment, repository enrichment, retries, deduplication, and restart safety. The prompt also strongly favors a clean Docker Compose experience from a fresh checkout.

There are two obvious implementation paths:

- add Sidekiq plus Redis
- keep the queue inside PostgreSQL

The expected load here is modest and source-limited. The real bottleneck is the unauthenticated GitHub API budget, not internal job throughput.

## Decision

Use a PostgreSQL-backed queue implemented with:

- `pipeline_jobs` rows as durable work items
- `FOR UPDATE SKIP LOCKED` for job claiming
- advisory locking for singleton poller behavior
- partial unique indexes for active-job deduplication
- lease expiry for crash recovery

## Consequences

### Positive

- one fewer service for reviewers to run and understand
- durable queue state lives beside the rest of the system state
- retries, dead-lettering, and deduplication stay easy to inspect with SQL
- the design remains proportionate to the assignment

### Negative

- lower throughput than a purpose-built queue like Sidekiq
- less mature operational tooling than Redis-backed job systems
- long-running jobs would need lease-heartbeat work before scaling this pattern up

## Alternatives Rejected

### Sidekiq + Redis

This would be a good production choice for a higher-throughput system, but it adds extra infrastructure without improving the core constraint in this assignment. For a reviewer, it increases setup and operational surface area more than it increases signal.

### Inline enrichment in the poller

This keeps the service count low, but it makes the hot path slower and less resilient. A slow or rate-limited enrichment fetch should not jeopardize durable feed capture.
