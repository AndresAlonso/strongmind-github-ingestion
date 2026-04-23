# StrongMind GitHub Push Event Ingestion Service

Canonical repository: [github.com/AndresAlonso/strongmind-github-ingestion](https://github.com/AndresAlonso/strongmind-github-ingestion#readme)

This project is a containerized Rails API that ingests GitHub public `PushEvent` activity, stores raw and structured event data in PostgreSQL, enriches events with actor and repository data, and optionally stores contributor avatars in S3-compatible object storage via MinIO.

The implementation is intentionally optimized for:

- reliable unattended ingestion
- explicit rate-limit behavior
- restart safety and idempotency
- easy local verification with Docker Compose

Supporting design documents:

- `DESIGN_BRIEF.md`
- `docs/architecture.md`

## Stack

- Ruby on Rails API-only application
- PostgreSQL as the system of record
- PostgreSQL-backed durable work queue for enrichment jobs
- MinIO for local S3-compatible object storage
- Docker and Docker Compose for local execution

## Configuration

Optional local setup:

```bash
cp .env.example .env
```

Docker Compose reads `.env` automatically, but this project also provides sane local defaults in `docker-compose.yml`, so the stack is still runnable from a clean checkout without creating `.env`.

The defaults in `.env.example` intentionally use simple local credentials so a reviewer can get the stack running quickly. For any real deployment, replace them with strong, unique secrets and inject them through the deployment platform or a secret manager instead of committing production values.

MinIO was chosen because it is easy to run locally in Docker Compose and speaks the same S3-style API that the app uses in production-oriented environments.

## Start The System

Live mode:

```bash
docker compose up --build
```

Deterministic fixture mode:

```bash
GITHUB_SOURCE_MODE=fixture docker compose up --build
```

Services started by `docker compose up --build`:

- `app`: Rails API on `http://localhost:3001` by default
- `worker`: continuous enrichment worker
- `db`: PostgreSQL
- `minio`: local object storage on `http://localhost:9000` and console on `http://localhost:9001`

## Using AWS S3 Instead Of MinIO

The storage layer uses the AWS S3 SDK, so moving from MinIO to AWS S3 is a configuration change rather than a code rewrite.

Typical production-oriented settings look like this:

```bash
OBJECT_STORAGE_ENDPOINT=
OBJECT_STORAGE_REGION=us-east-1
OBJECT_STORAGE_FORCE_PATH_STYLE=false
OBJECT_STORAGE_AUTO_CREATE_BUCKET=false
OBJECT_STORAGE_BUCKET=your-production-bucket
```

You can also omit `OBJECT_STORAGE_ACCESS_KEY` and `OBJECT_STORAGE_SECRET_KEY` when your platform provides AWS credentials through IAM or the default AWS credential chain.

## Data Retention

- `github_push_events`, `github_actors`, `github_repositories`, `pipeline_jobs`, `github_event_rejections`, and `github_feed_cursors` are retained indefinitely in the current implementation.
- `object_blobs` are only deleted after they become unreferenced and remain unreferenced longer than `OBJECT_BLOB_RETENTION_DAYS`.
- The default blob-retention window is `30` days.
- Blob cleanup is manual today and can be triggered with `docker compose run --rm app bundle exec rails github:cleanup_blobs`.

This means the database is intentionally append-heavy for core analytics data. The only built-in truncation policy today is for orphaned avatar blobs in object storage and their corresponding `object_blobs` rows.

## Run Ingestion

Reviewer path:

Run this from a second terminal after `docker compose up --build` is already running.

```bash
docker compose run --rm ingest
```

Deterministic fixture ingest:

```bash
docker compose run --rm -e GITHUB_SOURCE_MODE=fixture ingest
```

Optional continuous ingest loop:

```bash
docker compose run --rm -e LOOP=true ingest
```

If you re-run `docker compose run --rm ingest` within about a minute of the previous run, the service may log `ingest.skipped_waiting_for_poll_interval` and exit without polling again. That is intentional rate-limit behavior, not a failure. Fixture mode is the fastest way to verify the full flow repeatedly.

## Run Tests

Run this from a second terminal while the stack dependencies are available.

```bash
docker compose run --rm test
```

The test suite uses deterministic fixture mode and does not depend on the live GitHub API.

## API Endpoints

- `GET /`
- `GET /health`
- `GET /push_events`
- `GET /push_events/:github_event_id`
- `GET /pipeline_jobs`

Examples:

```bash
curl http://localhost:3001/
curl http://localhost:3001/health
curl http://localhost:3001/push_events
curl "http://localhost:3001/pipeline_jobs?status=retry_scheduled"
```

Set `APP_HOST_PORT` in `.env` if you want to expose the Rails API on a different local port.

## How To Verify It’s Working

### Logs to expect

Follow logs:

```bash
docker compose logs -f app worker
```

Expected ingest log events:

- `ingest.started`
- `ingest.completed`
- `ingest.not_modified`
- `ingest.rate_limited`

Expected worker log events:

- `worker.started`
- `worker.job_started`
- `worker.job_completed`
- `worker.job_rescheduled`
- `worker.job_dead_lettered`

### Database records to inspect

List push events:

```bash
docker compose exec db sh -lc 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "select github_event_id,status,repository_id,push_id,ref,head,before from github_push_events order by created_at desc;"'
```

List enrichment jobs:

```bash
docker compose exec db sh -lc 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "select id,job_type,status,attempt_count,last_error_class from pipeline_jobs order by id desc;"'
```

List enriched actors and repositories:

```bash
docker compose exec db sh -lc 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "select api_url,login,avatar_url from github_actors; select api_url,full_name from github_repositories;"'
```

List stored avatar references:

```bash
docker compose exec db sh -lc 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "select storage_key,bucket,source_url,byte_size from object_blobs;"'
```

### How long results should take

- In fixture mode, results should appear within a few seconds.
- In live mode, the public GitHub feed may be quiet or delayed.
- In live mode, unauthenticated GitHub requests may also be rate-limited depending on the shared IP environment.
- In live mode, re-running ingestion too quickly can intentionally skip polling until `next_poll_after`.

## Live Mode Behavior

By default, the service polls `https://api.github.com/events` without authentication.

When GitHub allows requests:

- `PushEvent` rows are stored in `github_push_events`
- actor and repository jobs are queued in `pipeline_jobs`
- the worker enriches them and updates event status

When GitHub rate-limits requests:

- the service logs the rate-limited condition
- the feed cursor records the next safe retry time
- enrichment jobs are deferred instead of crash-looping

This is intentional and part of the design.

## Deterministic Fixture Mode

Fixture mode exists to provide a deterministic equivalent of the live GitHub feed for tests and local verification.

Use it when:

- the live GitHub feed does not contain a recent `PushEvent`
- your environment is currently rate-limited
- you want a predictable demo path

Fixture assets live in `test/fixtures/github`.

## Security and Operational Notes

- The API surface is read-only.
- No GitHub token is required or used.
- Local credentials are provided through `.env.example` for convenience only; production should inject secure secrets at deploy time.
- Logs are emitted to stdout/stderr for `docker compose logs`.
- Rate-limit state, poll cursors, raw payloads, and queued work are all stored durably in PostgreSQL.
- Avatar storage is isolated from core ingestion so object storage failures do not prevent event capture.
