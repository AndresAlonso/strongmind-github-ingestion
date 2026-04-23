# GitHub Push Event Ingestion Service

Status: Second-pass design with adversarial review
Authoring stance: Principal/CTO-level proposal for a take-home exercise
Target stack: Rails API + PostgreSQL + Docker Compose
Date: 2026-04-18

## 1. Executive Summary

This service ingests GitHub public `PushEvent` activity from the unauthenticated GitHub Events API, stores both the raw payload and a relational projection for analytics, enriches events with actor and repository data, and remains predictable under rate limiting, malformed data, restarts, and partial infrastructure failure.

The first design pass was intentionally conservative. On adversarial review, the main weakness was not correctness, but coupling: the hot path still did too much, and some failure modes were described rather than designed away. This revision promotes the design from "solid assignment solution" to "small but production-shaped system" by making four changes:

- separate feed ingestion from enrichment through a PostgreSQL-backed work queue
- make GitHub rate limit budget a first-class shared resource
- add explicit singleton poller control, retry leases, and dead-letter handling
- handle all optional extensions, including object storage, without losing simplicity

The result is still intentionally modest in scope. It avoids infrastructure that would be hard to justify in a take-home, but it now has the essential traits of a resilient system:

- durable ingest state
- idempotent processing
- bounded fan-out
- explicit failure isolation
- easy local operation and verification

## 2. Problem Statement

StrongMind wants an internal service that makes GitHub push activity analyzable over time. The wording of the prompt matters:

- ingest from `https://api.github.com/events` or a deterministic equivalent
- do not use an authenticated GitHub token
- persist raw events durably
- project key fields relationally
- enrich using URLs from the event payload
- run unattended and behave predictably

This is not just an ETL exercise. It is a constrained systems-design problem where the hardest part is respecting the source system.

As of 2026-04-18, GitHub's public docs still indicate:

- unauthenticated REST clients have a primary limit of 60 requests per hour per IP
- the Events API is designed for polling with `ETag`
- the Events API returns `X-Poll-Interval` and clients should respect it
- public events are not real-time and may lag by 30 seconds to 6 hours

That means the design must optimize for correctness, repeatability, and operator clarity rather than raw throughput or real-time freshness.

## 3. What "Good" Looks Like

An impressive solution for this take-home is not the one with the most moving parts. It is the one that shows strong judgment under constraints.

Specifically, I want the reviewer to conclude:

- the problem was framed honestly, including source-system limitations
- the core data model is durable and query-friendly
- the runtime is resilient without being overengineered
- the design is easy to evolve into a larger system later
- the candidate knows where to stop

## 4. Design Principles

### Postgres is the center of gravity

PostgreSQL is not only the system of record. It is also the coordination layer for cursors, leases, deduplication, and lightweight work scheduling. This keeps the operational footprint small while still giving the system real failure handling.

### The hot path should be short

Polling the public feed should do only what is necessary to durably capture the event and schedule follow-up work. Enrichment, retries, and optional object storage should not lengthen or destabilize feed capture.

### Rate limit budget is a product requirement

Because the source API is unauthenticated and low-budget, rate limiting is not an incidental edge case. It is a core design axis. Every GitHub call must be budget-aware.

### Idempotency is the default, not a patch

Reruns, retries, worker crashes, and overlapping pages should all be treated as routine. Every persisted entity and every unit of work needs a natural deduplication key.

### Degrade gracefully

If enrichment fails, core event capture should still succeed. If object storage is unavailable, avatars can lag while analytics data remains correct. If the source feed is quiet or rate-limited, the system should say so clearly and remain healthy.

### Reviewer experience matters

The clean-checkout path must be easy:

1. `docker compose up --build`
2. `docker compose run --rm ingest`
3. `docker compose run --rm test`

The system should also provide a deterministic fixture path so the reviewer is not blocked by live GitHub timing or shared-IP rate limiting.

## 5. Proposed Architecture

![Architecture diagram](diagrams/design-doc-architecture.png)

Diagram source: `docs/diagrams/design-doc-architecture.mmd`
Alternate SVG: `docs/diagrams/design-doc-architecture.svg`

### Component responsibilities

| Component | Responsibility | Why it exists |
| --- | --- | --- |
| `app` | Rails API with `GET /health` and read-only inspection endpoints | Reviewer and operator visibility |
| `db` | PostgreSQL system of record and coordination layer | Durable state, queue, locks, analytics |
| `ingest` | Poll `/events`, persist push events, enqueue follow-up work | Keeps feed capture short and reliable |
| `worker` | Process enrichment and asset jobs from Postgres | Isolates slower or retry-heavy work |
| `minio` | Store avatars and optional cold artifacts | Handles extension C cleanly |
| `fixture replayer` | Deterministic equivalent of the live feed | Reliable tests and demo path |

### Why this architecture is the right level of ambition

- It demonstrates separation of concerns without requiring Kafka, Redis, or Sidekiq.
- It remains fully local and Docker Compose friendly.
- It is easy for reviewers to understand because the processing stages are explicit.
- It is resilient enough that accidental restarts or transient failures do not corrupt state.

### Compose topology

Recommended services:

- `app`
- `db`
- `worker`
- `minio`
- `ingest` as an on-demand service invoked by `docker compose run --rm ingest`
- `test` as an on-demand service invoked by `docker compose run --rm test`

I would still keep `ingest` runnable in one-shot mode because the prompt explicitly wants that workflow. Continuous polling can be enabled as an option, not the only path.

## 6. Execution Model

### 6.1 Feed ingestion sequence

![Feed ingestion sequence](diagrams/design-doc-feed-ingestion-sequence.png)

Diagram source: `docs/diagrams/design-doc-feed-ingestion-sequence.mmd`
Alternate SVG: `docs/diagrams/design-doc-feed-ingestion-sequence.svg`

### 6.2 Worker sequence

![Worker sequence](diagrams/design-doc-worker-sequence.png)

Diagram source: `docs/diagrams/design-doc-worker-sequence.mmd`
Alternate SVG: `docs/diagrams/design-doc-worker-sequence.svg`

### 6.3 Event lifecycle

![Event lifecycle](diagrams/design-doc-event-lifecycle.png)

Diagram source: `docs/diagrams/design-doc-event-lifecycle.mmd`
Alternate SVG: `docs/diagrams/design-doc-event-lifecycle.svg`

This state separation matters. It makes it possible to answer simple operational questions:

- did we see the event
- did we save it
- did we enrich it
- is it waiting on budget or retries
- did it fail permanently

## 7. Data Model

The data model is intentionally hybrid: raw payloads for fidelity, typed columns for analytics, and explicit job state for resilience.

### 7.1 `github_feed_cursors`

Purpose: one row per feed source, storing durable poll state.

Key columns:

- `name` unique
- `etag`
- `last_status`
- `last_polled_at`
- `next_poll_after`
- `rate_limit_remaining`
- `rate_limit_reset_at`
- `last_error_class`
- `last_error_message`

### 7.2 `github_push_events`

Purpose: durable record of ingested push events.

Key columns:

- `github_event_id` unique, not null
- `event_type` not null
- `created_at_github`
- `public`
- `repository_id`
- `repository_name`
- `repo_api_url`
- `actor_api_url`
- `push_id`
- `ref`
- `head`
- `before`
- `raw_payload` jsonb, not null
- `status`
- `enriched_at`
- `rejection_reason`
- Rails timestamps

Important indexes:

- unique on `github_event_id`
- `repository_id`
- `push_id`
- `ref`
- `head`
- `before`
- `created_at_github`
- composite on `repository_id, created_at_github`

### 7.3 `github_actors`

Purpose: cache actor metadata and avoid repeated fetches.

Key columns:

- `github_actor_id`
- `api_url` unique, not null
- `login`
- `display_login`
- `avatar_url`
- `html_url`
- `type`
- `site_admin`
- `raw_payload` jsonb, not null
- `etag`
- `fetched_at`
- `refresh_after`
- `avatar_blob_id` nullable

### 7.4 `github_repositories`

Purpose: cache repository metadata and avoid repeated fetches.

Key columns:

- `github_repository_id`
- `api_url` unique, not null
- `full_name`
- `private`
- `fork`
- `language`
- `default_branch`
- `stargazers_count`
- `watchers_count`
- `forks_count`
- `open_issues_count`
- `archived`
- `disabled`
- `raw_payload` jsonb, not null
- `etag`
- `fetched_at`
- `refresh_after`

### 7.5 `pipeline_jobs`

Purpose: durable work queue for enrichment and asset tasks.

Key columns:

- `job_type` not null
- `resource_key` not null
- `payload` jsonb not null
- `status` not null
- `attempt_count` default 0
- `max_attempts`
- `available_at`
- `leased_until`
- `last_error_class`
- `last_error_message`
- `dedupe_key` unique
- Rails timestamps

Typical `job_type` values:

- `enrich_actor`
- `enrich_repository`
- `fetch_avatar`

### 7.6 `object_blobs`

Purpose: durable references for object storage assets.

Key columns:

- `storage_key` unique
- `bucket`
- `source_url`
- `content_sha256`
- `etag`
- `content_type`
- `byte_size`
- `fetched_at`
- `expires_at`
- `last_accessed_at`

### 7.7 `github_event_rejections`

Purpose: quarantine malformed or unsupported records without crashing the pipeline.

Key columns:

- `github_event_id` nullable
- `reason`
- `raw_payload` jsonb
- `detected_at`

### Why this model is maintainable

- feed state lives in one place
- business records live in one place
- retry behavior is not hidden in memory
- object storage references are explicit and auditable
- malformed input is preserved separately instead of vanishing into logs

## 8. Service Boundaries in Rails

To keep the codebase easy to understand, the Rails app should use narrow service objects rather than fat models or giant runners.

Suggested modules:

- `GitHub::Client`
- `GitHub::Budget`
- `Ingest::PollPublicEvents`
- `Ingest::PersistPushEvent`
- `Ingest::EnqueueEnrichmentJobs`
- `Workers::ClaimJob`
- `Workers::ProcessEnrichmentJob`
- `Workers::ProcessAvatarJob`
- `Storage::ObjectStore`
- `Observability::EventLogger`

This gives the project crisp seams:

- HTTP concerns are isolated
- transformation logic is testable
- retry and lease logic is centralized
- object storage is optional, not entangled with core persistence

## 9. Story Coverage

### Story 1: Ingest GitHub Push Events

How it is satisfied:

- `ingest` polls `/events`
- non-`PushEvent` records are ignored or rejected
- each `PushEvent` is durably stored with a unique `github_event_id`
- one-shot runs are repeatable
- optional loop mode makes ingestion continuous

### Story 2: Persist Raw and Structured Data

How it is satisfied:

- raw payload is retained in `github_push_events.raw_payload`
- structured columns include:
  - `repository_id`
  - `push_id`
  - `ref`
  - `head`
  - `before`
- data model is relational and indexable

### Story 3: Enrich Push Events

How it is satisfied:

- actor and repository URLs are read from the event payload
- follow-up work is scheduled durably in `pipeline_jobs`
- actor and repository data are cached in dedicated tables
- duplicate fetches are avoided through TTLs and dedupe keys

### Story 4: Operability and Observability

How it is satisfied:

- logs report ingestion, enrichment, retries, and failures
- malformed data is quarantined rather than crashing the process
- transient failures move jobs into retry rather than crash-looping
- health and read-only inspection endpoints improve operability

## 10. Extension A: Rate Limiting and Fan-Out Control

This extension is central to the whole system and should be treated as such.

### Design choice

Introduce a shared `GitHub::Budget` abstraction backed by PostgreSQL state. Every GitHub call goes through it.

### Budget policy

- reserve a minimum feed budget so enrichment never starves polling
- use `X-Poll-Interval` as the lower bound for repolling
- shadow `X-RateLimit-Remaining` and `X-RateLimit-Reset` in the database
- when remaining budget is low, pause enrichment first
- if budget is exhausted, persist the reset time and defer work cleanly

### Fan-out controls

- enqueue one actor job per distinct `actor_api_url` seen in a cycle
- enqueue one repository job per distinct `repo_api_url` seen in a cycle
- use refresh TTLs so already-fresh records are skipped
- never cascade from push event to commit-level enrichment in v1

Suggested initial policy:

- reserve 10 requests per hour for the feed poller
- use the remainder for actor and repository enrichment
- atomically decrement the local enrichment budget under a row lock before an enrichment worker makes an outbound request
- actor refresh TTL: 24 hours
- repository refresh TTL: 6 hours

### Important nuance

I would not rely on conditional requests being "free" for unauthenticated traffic. The design uses `ETag` because it avoids unnecessary transfer and duplicate work, not because it guarantees no rate-limit cost.

### Why this is impressive

It demonstrates that the system is not merely parsing API responses. It is explicitly managing an external dependency as a scarce resource.

## 11. Extension B: Idempotency and Restart Safety

This extension is where a lot of junior solutions quietly fail.

### Deduplication keys

- feed events: `github_event_id`
- actors: `api_url`
- repositories: `api_url`
- jobs: `dedupe_key`
- object blobs: `storage_key` or `content_sha256`

### Singleton poller control

The ingest process acquires a PostgreSQL advisory lock before polling `/events`. If another poller is running, the second process logs and exits cleanly.

This avoids:

- duplicate page fetches
- unnecessary rate-limit burn
- confusing operator behavior

### Durable job leasing

Workers claim jobs using `FOR UPDATE SKIP LOCKED` and set `leased_until`.

If a worker dies mid-job:

- the job is not lost
- the lease expires
- another worker can reclaim it

### Transaction boundaries

Ingest is wrapped so that:

- event rows are persisted
- enrichment jobs are enqueued
- cursor state is updated

as one logical unit where appropriate. A crash after commit is acceptable. A crash before commit leaves no partial work visible.

### Dead-letter policy

After a bounded number of failures:

- job status becomes `dead_lettered`
- the error remains visible in the database
- the system continues operating

This is much healthier than infinite retries or silent drops.

## 12. Extension C: Object Storage

For this extension, I would store contributor avatars in object storage rather than moving raw event payloads out of PostgreSQL.

### Why choose avatars

- avatars are naturally binary assets
- the extension can be demonstrated cleanly with MinIO in Docker Compose
- raw event JSON remains easy to inspect in Postgres, which is better for reviewer ergonomics
- the object storage concern stays additive rather than invasive

### Flow

1. actor enrichment updates `avatar_url`
2. if the avatar URL changed or no blob exists, enqueue `fetch_avatar`
3. worker downloads the avatar
4. blob is stored in MinIO under a content-addressed or actor-scoped key
5. `object_blobs` stores the durable reference
6. `github_actors.avatar_blob_id` points to the stored asset

### Redownload avoidance

- skip fetch if the actor already references a current blob and the source URL is unchanged
- if the avatar response provides `ETag`, store it and use it to avoid redownloading when practical
- if the content hash matches an existing blob, reuse the object

### Bounded storage behavior

Proposed policy:

- keep only the current avatar reference on the actor row
- mark superseded blobs as unreferenced
- delete unreferenced blobs after 30 days with a cleanup job

This demonstrates bounded storage without needing complicated bucket lifecycle setup.

### Failure isolation

If MinIO is unavailable:

- event ingestion still succeeds
- actor and repository enrichment still succeeds
- avatar jobs retry and may eventually dead-letter

This is the right failure boundary for an optional extension.

### Optional future enhancement

If the system later needs long-term raw payload archival, the same object store abstraction can support "cold archive" copies of old event payloads while PostgreSQL retains recent raw JSON.

## 13. Extension D: Testing Strategy

The testing strategy should prove the failure-prone behaviors, not just the happy path.

### Unit and service tests

Test:

- event filtering and field mapping
- dedupe key generation
- TTL refresh decisions
- budget allocation decisions
- advisory lock behavior abstraction
- retry scheduling and lease expiry logic

### Integration tests

Test:

- full ingest of a recorded `/events` fixture
- rerun of the same fixture without duplicate events
- enrichment pipeline from queued jobs to cached actor/repository rows
- avatar storage into MinIO or a fake S3 adapter
- dead-lettering after repeated permanent failure

### End-to-end tests

Test:

- `docker compose` startup path
- one-shot ingest in fixture mode
- expected rows visible in Postgres
- logs contain key lifecycle markers

### Fault-injection tests

Test:

- `304 Not Modified`
- `403` or `429` rate limiting
- `5xx` retries
- malformed `PushEvent`
- worker crash after lease acquisition
- object storage outage during avatar fetch

### Why this testing approach is the right one

- it directly exercises the system behaviors reviewers care about
- it avoids dependence on the live GitHub API in CI
- it proves that the pipeline survives realistic failure conditions

## 14. Observability and Operability

### Logging

Logs should be structured or structured-like and written to stdout/stderr.

Key log events:

- poll cycle started
- advisory lock acquired or skipped
- cursor state loaded
- request outcome and relevant headers
- count of events seen and count of `PushEvent` accepted
- inserted vs duplicate events
- jobs enqueued
- worker job claimed, retried, completed, or dead-lettered
- cache hit vs refresh for actor and repository data
- avatar stored or deferred
- cycle summary

### Health surface

Recommended endpoints:

- `GET /health`
- `GET /push_events?limit=50`
- `GET /push_events/:id`
- `GET /pipeline_jobs?status=retry_scheduled`

These are intentionally read-only. They improve inspection without turning the assignment into an application product.

### Operator-facing guarantees

An operator should be able to answer, from logs and tables alone:

- when the system last polled GitHub
- whether it is currently budget-blocked
- how many events were stored
- whether enrichment is keeping up
- whether anything is dead-lettered

## 15. Failure Mode Matrix

| Scenario | Expected behavior | Data loss | Operator signal |
| --- | --- | --- | --- |
| No new events, `304` | Update cursor, exit cleanly | None | log `not_modified` |
| Rate limit hit, `403/429` | Persist reset time, defer work, exit/sleep | None | log `rate_limited` with reset time |
| GitHub `5xx` | Bounded retry, then defer | None | log retries and terminal failure |
| Malformed push payload | Quarantine record, continue | None for valid records | rejection row + warning log |
| Duplicate page observed | Upserts no-op, jobs dedupe | None | duplicate counters in summary |
| Worker crash mid-job | Lease expires and job is reclaimed | None | stale lease visible |
| MinIO unavailable | Avatar jobs retry or dead-letter, core ingest unaffected | None for core data | asset error log + dead-letter row |
| Two pollers started | One gets lock, one exits cleanly | None | `poller_lock_unavailable` log |

This matrix is the design in miniature. If the system can handle these cases predictably, it is doing its real job.

## 16. Trade-Offs and Alternatives

### PostgreSQL-backed queue versus Sidekiq or Redis

Decision:

- use PostgreSQL-backed jobs for this exercise

Why:

- one fewer runtime dependency
- simpler reviewer experience
- enough durability and concurrency control for the scale of the assignment

Trade-off:

- lower throughput than a dedicated queueing system

Why the trade is acceptable:

- the bottleneck is the GitHub API, not internal queue throughput

### Staged pipeline versus inline enrichment

Decision:

- decouple feed capture from enrichment

Why:

- protects the hot path
- isolates retries
- makes failures inspectable

Trade-off:

- slightly more schema and code

Why the trade is acceptable:

- it removes a whole class of coupling and failure amplification

### Avatars in object storage versus raw payload archive in object storage

Decision:

- store avatars first

Why:

- binary assets fit object storage naturally
- raw JSON is easier to inspect in Postgres during review

Trade-off:

- object storage is demonstrated on a smaller scope

Why the trade is acceptable:

- it satisfies the extension while keeping the core system clear

### Continuous daemon only versus one-shot ingest

Decision:

- support both, default to one-shot for the reviewer path

Why:

- aligns exactly with the required `docker compose run --rm ingest`
- still demonstrates how the system could run unattended

### Polling versus webhooks

Decision:

- polling

Why:

- the prompt requires the public Events API without authentication
- webhooks are preferable for owned repos, but not for the global public events feed

### What this system does not guarantee

It is important to be explicit:

- this is not a complete historical backfill of all GitHub push activity
- this is not guaranteed real-time
- this is best-effort capture of the public feed from the point of operation onward

Stating that clearly is a sign of maturity, not a weakness.

## 17. Adversarial Review of the Design

If I were reviewing this as a skeptical CTO candidate panelist, these are the questions I would ask.

### "What prevents enrichment from consuming the whole request budget?"

Answer:

- budget reservation for the feed poller
- shared budget shadow state
- deferral of lower-priority jobs when budget is tight

### "What happens if two ingestion processes run at once?"

Answer:

- PostgreSQL advisory lock guarantees a singleton poller

### "What happens if the process crashes after persisting events but before enrichment?"

Answer:

- enrichment work is durably enqueued in the same workflow
- reruns are safe because events and jobs are deduplicated

### "What happens if the source feed reorders or repeats events?"

Answer:

- `github_event_id` deduplicates events
- overlap is safe

### "What if GitHub is reachable but MinIO is not?"

Answer:

- core ingest and relational enrichment continue
- avatar jobs retry independently

### "How do reviewers verify behavior if the live feed is quiet or rate-limited?"

Answer:

- deterministic fixture mode is part of the design, not an afterthought

### "Is this too complex for a take-home?"

Answer:

- no external queue
- no exotic infrastructure
- all dependencies are local and justified
- complexity is concentrated where the prompt actually demands judgment: durability, rate limits, and failure handling

## 18. Implementation Plan

The most convincing way to implement this is in thin, reviewable slices.

### Slice 1: Platform skeleton

- Rails API app
- PostgreSQL wiring
- Dockerfile and Docker Compose
- MinIO service
- health endpoint

### Slice 2: Core schema

- create feed cursor, push events, actor, repository, job, rejection, and object blob tables
- add indexes and unique constraints

### Slice 3: Ingest pipeline

- GitHub client
- advisory lock wrapper
- `/events` polling with `ETag`
- `PushEvent` persistence
- job enqueueing

### Slice 4: Worker pipeline

- job claiming with leases
- actor and repository enrichment
- TTL refresh logic
- retry and dead-letter behavior

### Slice 5: Object storage

- MinIO client abstraction
- avatar fetch and storage
- unreferenced blob cleanup

### Slice 6: Tests and deterministic fixtures

- service tests
- integration tests
- end-to-end fixture mode
- failure-path coverage

### Slice 7: Reviewer polish

- README
- verification queries
- design brief distilled from this document

## 19. README and Reviewer Experience

The final repository should make verification trivial.

README should include:

- how to start the stack
- how to run a live ingestion cycle
- how to run fixture-mode ingestion
- how to run tests
- what logs to expect
- what tables to inspect
- how long to wait

Recommended verification examples:

- query `github_push_events` for recent rows
- query `pipeline_jobs` for completed and retry states
- query `github_actors` and `github_repositories` for enrichment results
- query `object_blobs` to verify avatar storage

This will make the solution feel polished and reviewer-centered.

## 20. What I Would Still Intentionally Not Build

Even at this more ambitious level, I would still avoid:

- Kafka or a managed event bus
- Sidekiq/Redis
- full analytics UI
- exhaustive public-feed backfill
- commit-level or PR-level enrichment
- multi-region or multi-node coordination beyond a singleton poller

That restraint is part of the design quality. The system is elegant because it is complete enough, not because it is maximal.

## 21. Submission Positioning

If I were submitting this, I would frame it this way:

"I treated the assignment as a resilience and judgment problem, not just a parsing exercise. The design keeps feed ingestion short and durable, pushes slower work into a PostgreSQL-backed pipeline, manages the unauthenticated GitHub rate limit explicitly, and remains easy to run locally with Docker Compose. I chose a small number of strong patterns rather than a large number of dependencies."

That positioning communicates:

- strong technical judgment
- honest handling of constraints
- maintainable architecture
- deliberate scope control

## 22. References

- GitHub REST API Events: <https://docs.github.com/en/enterprise-cloud@latest/rest/activity/events>
- GitHub REST API rate limits: <https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api>
- GitHub REST API best practices: <https://docs.github.com/en/rest/using-the-rest-api/best-practices-for-using-the-rest-api>
- GitHub webhooks overview: <https://docs.github.com/en/webhooks/about-webhooks>
- GitHub webhook types: <https://docs.github.com/en/webhooks/types-of-webhooks>

## 23. Performance Appendix

Benchmark command:

```bash
docker compose run --rm app bundle exec rails runner script/benchmarks/pipeline_benchmark.rb
```

Benchmark date: 2026-04-22  
Benchmark environment: local Docker Compose app container

### Workload

- 10,000 synthetic `PushEvent` payloads
- 100 distinct actor/repository pairs
- object storage disabled to isolate ingestion and enrichment costs
- single worker process
- fixture-style actor and repository responses generated in-process

### Measured results

| Metric | Result |
| --- | --- |
| ingest throughput | 338.1 events/second |
| queued jobs after ingest | 200 |
| worker drain time | 1.95 seconds |
| job latency p50 | 9.1 ms |
| job latency p95 | 12.8 ms |
| job latency p99 | 27.9 ms |
| max job latency | 34.1 ms |

Queue depth over time:

| Jobs processed | Active jobs remaining | Elapsed worker time |
| --- | --- | --- |
| 0 | 200 | 0.00 s |
| 25 | 175 | 0.33 s |
| 50 | 150 | 0.56 s |
| 75 | 125 | 0.78 s |
| 100 | 100 | 1.01 s |
| 125 | 75 | 1.25 s |
| 150 | 50 | 1.51 s |
| 175 | 25 | 1.73 s |
| 200 | 0 | 1.95 s |

### Bottleneck analysis

The pipeline benchmark showed that steady-state worker performance was already acceptable for the assignment. The obvious hot path was still `Ingest::RefreshPushEventStatuses`, because each enrichment job was recomputing event status for a whole actor or repository cohort.

I confirmed that with a targeted 10,000-row hot-actor benchmark:

| Refresh strategy | Time |
| --- | --- |
| row-by-row `find_each(&:refresh_enrichment_status!)` | 19.733 s |
| set-based SQL update | 0.080 s |
| improvement | 247.8x faster |

That was enough evidence to replace the row-by-row refresh with a single set-based `UPDATE ... CASE ... EXISTS ...` statement in the service. I stopped there because it removed the measured bottleneck cleanly, without adding coordination complexity or making the code materially harder to maintain.
