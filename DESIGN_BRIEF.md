# Design Brief: GitHub Push Event Ingestion Service

Date: 2026-04-18
Target stack: Rails API + PostgreSQL + Docker Compose

## Overview

The goal is to build a small internal service that ingests GitHub public `PushEvent` activity, stores it durably for later analysis, enriches it with actor and repository data, and behaves predictably under failure.

I optimized this design around three principles:

- easy to understand
- reliable under normal and failure conditions
- easy to maintain without unnecessary infrastructure

Under the assignment constraints, the hardest problem is not parsing JSON. It is managing the unauthenticated GitHub API responsibly. GitHub's public Events API is low-budget, poll-based, and not real-time, so the design focuses on bounded work, idempotency, and explicit failure handling rather than throughput.

## Architecture

The system is intentionally split into two stages:

1. a short-lived poller that captures `PushEvent` records and stores them durably
2. a small worker that performs slower follow-up work like enrichment and avatar storage

This keeps ingestion reliable even when enrichment is slow or temporarily failing.

![Architecture diagram](docs/diagrams/design-brief-architecture.png)

Diagram source: `docs/diagrams/design-brief-architecture.mmd`
Alternate SVG: `docs/diagrams/design-brief-architecture.svg`

### Why this shape

- The poller does the minimum possible work: fetch, filter, persist, enqueue.
- PostgreSQL is the center of gravity: source-of-truth data, polling cursor, deduplication, and lightweight job queue all live in one place.
- The worker isolates retries and slower network calls from the feed ingestion path.
- MinIO handles the object-storage extension without complicating the core path.
- Because the app uses the AWS S3 SDK, MinIO is a local deployment choice rather than a storage lock-in point.

## Processing Flow

![Processing flow diagram](docs/diagrams/design-brief-processing-flow.png)

Diagram source: `docs/diagrams/design-brief-processing-flow.mmd`
Alternate SVG: `docs/diagrams/design-brief-processing-flow.svg`

### Ingestion

- Poll `https://api.github.com/events`
- Respect `ETag`, `X-Poll-Interval`, and rate-limit headers
- Process only `PushEvent`
- Store the raw event payload plus relational fields needed for querying
- Enqueue follow-up enrichment work

### Enrichment

- Fetch actor and repository data using URLs from the event payload
- Cache enriched records in dedicated tables
- Use TTLs and dedupe keys to avoid repeated fetches
- Optionally store contributor avatars in object storage

## Data Model

I would use a hybrid model: raw JSON for fidelity and typed columns for analytics.

Core tables:

- `github_feed_cursors`: persisted `ETag`, poll timing, and rate-limit state
- `github_push_events`: durable event record with raw payload and queryable columns
- `github_actors`: cached actor metadata
- `github_repositories`: cached repository metadata
- `pipeline_jobs`: PostgreSQL-backed durable job queue
- `object_blobs`: references to stored avatar assets
- `github_event_rejections`: malformed or unsupported records that should not crash the pipeline

At minimum, `github_push_events` exposes these fields without JSON parsing:

- `repository_id`
- `push_id`
- `ref`
- `head`
- `before`

## Key Design Decisions and Trade-Offs

| Decision | Why | Trade-off |
| --- | --- | --- |
| Rails API-only | Matches the preferred stack and keeps the codebase familiar | Less lightweight than a plain Ruby script |
| PostgreSQL-backed queue | No Redis/Sidekiq dependency; durable and reviewer-friendly | Lower throughput than a dedicated queue |
| Short poller + worker | Keeps ingestion reliable and easy to reason about | Slightly more schema and orchestration |
| Raw JSON + structured columns | Supports both auditability and analytics | Some duplication of source data |
| One-shot ingest by default | Matches `docker compose run --rm ingest` exactly | Continuous mode is an extra path |
| Avatar storage in MinIO | Clean local way to satisfy object-storage extension | Adds one more service to Compose |

## Reliability Model

The service is designed so that reruns and partial failures are normal.

### Idempotency and restart safety

- `github_event_id` uniquely identifies ingested events
- actor and repository rows are keyed by API URL
- background jobs use unique dedupe keys
- the poller uses a PostgreSQL advisory lock so only one poller runs at a time
- workers lease jobs and can recover them after crashes

### Failure handling

- `304 Not Modified`: update cursor and exit cleanly
- `403` or `429`: persist next safe retry time and stop cleanly
- transient `5xx` or network failures: bounded retries with backoff
- malformed data: quarantine it and continue
- worker failure: lease expires and another worker can retry
- object storage failure: avatar work retries independently; core ingestion still succeeds

## Handling the Optional Extensions

### Extension A: Rate limiting and fan-out control

- Treat GitHub request budget as a shared resource
- Reserve poller budget so enrichment cannot starve ingestion; workers atomically decrement local enrichment budget under a row lock before making outbound enrichment calls
- Use TTLs so enrichment refreshes only when data is missing or stale

### Extension B: Idempotency and restart safety

- Unique constraints, advisory locks, durable jobs, and retry leases
- Dead-letter failed jobs after a bounded number of attempts

### Extension C: Object storage

- Store contributor avatars in MinIO locally, with a straightforward path to AWS S3 later
- Keep only durable references in Postgres
- Avoid re-downloading unchanged avatars
- Delete unreferenced blobs after a retention window

### Extension D: Testing strategy

- unit tests for mapping, TTL logic, deduplication, and retry behavior
- integration tests for full ingest and enrichment flows using fixtures
- failure-path tests for rate limits, malformed payloads, and worker crashes

## What I Intentionally Did Not Build

- no webhook integration
- no full historical GitHub backfill
- no analytics UI
- no Redis, Kafka, or external queueing system
- no commit-level or pull-request-level enrichment

These were deliberate omissions. They would add complexity without improving the reviewer experience or the core requirements of the assignment.

## Why I Think This Is the Right Design

This design is intentionally small, but it is not simplistic.

It is easy to understand because the responsibilities are clear:

- poller captures source events
- PostgreSQL stores durable state
- worker performs retryable follow-up work
- optional object storage handles binary assets

It is reliable because every important part of the workflow is durable and idempotent.

It is maintainable because it uses a small number of well-understood building blocks and avoids adding infrastructure that the problem does not need.
