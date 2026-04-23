require "benchmark"
require "digest"
require "json"
require "logger"

class PipelineBenchmark
  EVENT_COUNT = 10_000
  DISTINCT_PAIRS = 100
  SAMPLE_INTERVAL = 25

  class FixtureClient
    def initialize(pair_count:)
      @actor_payloads = {}
      @repository_payloads = {}

      pair_count.times do |index|
        @actor_payloads[actor_url(index)] = actor_payload(index)
        @repository_payloads[repo_url(index)] = repository_payload(index)
      end
    end

    def fetch_json(url:, etag: nil)
      body = @actor_payloads[url] || @repository_payloads[url]
      raise "No benchmark fixture for #{url}" if body.blank?

      Github::Response.new(
        status: 200,
        headers: {
          "etag" => %("#{Digest::SHA256.hexdigest(url)[0, 12]}"),
          "x-ratelimit-remaining" => "5000",
          "x-ratelimit-reset" => 2.hours.from_now.to_i.to_s
        },
        body:,
        url:
      )
    end

    private

    def actor_url(index)
      "https://api.github.com/users/bench-user-#{index.to_s.rjust(3, "0")}"
    end

    def repo_url(index)
      "https://api.github.com/repos/bench-org/repo-#{index.to_s.rjust(3, "0")}"
    end

    def actor_payload(index)
      url = actor_url(index)
      {
        "id" => 800_000 + index,
        "login" => "bench-user-#{index.to_s.rjust(3, "0")}",
        "name" => "Bench User #{index}",
        "avatar_url" => "https://avatars.githubusercontent.com/u/#{800_000 + index}?v=4",
        "html_url" => "https://github.com/bench-user-#{index.to_s.rjust(3, "0")}",
        "type" => "User",
        "site_admin" => false,
        "url" => url
      }
    end

    def repository_payload(index)
      url = repo_url(index)
      {
        "id" => 900_000 + index,
        "url" => url,
        "full_name" => "bench-org/repo-#{index.to_s.rjust(3, "0")}",
        "private" => false,
        "fork" => false,
        "language" => "Ruby",
        "default_branch" => "main",
        "stargazers_count" => index,
        "watchers_count" => index,
        "forks_count" => index / 2,
        "open_issues_count" => index % 7,
        "archived" => false,
        "disabled" => false
      }
    end
  end

  def call
    puts JSON.pretty_generate(
      generated_at: Time.current.iso8601,
      benchmark_environment: "docker compose app container",
      event_count: EVENT_COUNT,
      distinct_actor_repository_pairs: DISTINCT_PAIRS,
      pipeline: benchmark_pipeline,
      hot_actor_refresh: benchmark_hot_actor_refresh
    )
  end

  private

  def benchmark_pipeline
    reset_data!
    payloads = build_event_payloads
    client = FixtureClient.new(pair_count: DISTINCT_PAIRS)
    processor = Workers::ProcessNextJob.new(
      client:,
      object_store: Storage::ObjectStore.new(enabled: false, bucket: "benchmark-bucket")
    )

    ingest_seconds = Benchmark.realtime do
      payloads.each { |payload| Ingest::PersistPushEvent.new(payload).call }
    end

    queue_depth_samples = [
      {
        jobs_processed: 0,
        active_jobs: active_queue_depth,
        elapsed_seconds: 0.0
      }
    ]

    job_latencies_ms = []
    jobs_processed = 0
    worker_elapsed = 0.0

    silence_logs do
      loop do
        started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        processed = processor.call
        break unless processed

        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
        worker_elapsed += elapsed
        jobs_processed += 1
        job_latencies_ms << (elapsed * 1000.0)

        depth = active_queue_depth
        next unless (jobs_processed % SAMPLE_INTERVAL).zero? || depth.zero?

        queue_depth_samples << {
          jobs_processed:,
          active_jobs: depth,
          elapsed_seconds: worker_elapsed.round(3)
        }
      end
    end

    {
      ingest_seconds: ingest_seconds.round(3),
      ingest_events_per_second: (EVENT_COUNT / ingest_seconds).round(1),
      queued_jobs_after_ingest: queue_depth_samples.first.fetch(:active_jobs),
      completed_jobs: PipelineJob.where(status: "completed").count,
      worker_seconds: worker_elapsed.round(3),
      job_latency_ms: {
        p50: percentile(job_latencies_ms, 50),
        p95: percentile(job_latencies_ms, 95),
        p99: percentile(job_latencies_ms, 99),
        max: job_latencies_ms.max.to_f.round(1)
      },
      queue_depth_samples:
    }
  end

  def benchmark_hot_actor_refresh
    reset_data!

    actor_url = "https://api.github.com/users/hot-actor"
    repo_url = "https://api.github.com/repos/bench-org/hot-repo"
    now = Time.current

    GithubActor.create!(
      api_url: actor_url,
      login: "hot-actor",
      refresh_after: 2.hours.from_now,
      raw_payload: { "url" => actor_url }
    )
    GithubRepository.create!(
      api_url: repo_url,
      full_name: "bench-org/hot-repo",
      refresh_after: 2.hours.from_now,
      raw_payload: { "url" => repo_url }
    )

    GithubPushEvent.insert_all!(
      EVENT_COUNT.times.map do |index|
        {
          github_event_id: "hot_evt_#{index}",
          event_type: "PushEvent",
          actor_api_url: actor_url,
          repo_api_url: repo_url,
          repository_id: 999_001,
          repository_name: "bench-org/hot-repo",
          push_id: 2_000_000 + index,
          ref: "refs/heads/main",
          head: format("%040x", index + 1),
          before: format("%040x", index),
          created_at_github: now,
          status: "persisted",
          raw_payload: { "id" => "hot_evt_#{index}" },
          created_at: now,
          updated_at: now
        }
      end
    )

    legacy_scope = GithubPushEvent.where.not(status: "rejected").where(actor_api_url: actor_url)
    row_by_row_seconds = Benchmark.realtime do
      legacy_scope.find_each(&:refresh_enrichment_status!)
    end

    GithubPushEvent.update_all(status: "persisted", enriched_at: nil, updated_at: Time.current)

    set_based_seconds = Benchmark.realtime do
      Ingest::RefreshPushEventStatuses.new(actor_api_url: actor_url).call
    end

    {
      affected_events: EVENT_COUNT,
      row_by_row_seconds: row_by_row_seconds.round(3),
      set_based_seconds: set_based_seconds.round(3),
      speedup: (row_by_row_seconds / set_based_seconds).round(1)
    }
  end

  def build_event_payloads
    EVENT_COUNT.times.map do |index|
      pair = index % DISTINCT_PAIRS

      {
        "id" => "evt_bench_#{index}",
        "type" => "PushEvent",
        "public" => true,
        "created_at" => "2026-04-22T12:00:00Z",
        "actor" => {
          "url" => "https://api.github.com/users/bench-user-#{pair.to_s.rjust(3, "0")}"
        },
        "repo" => {
          "id" => 900_000 + pair,
          "name" => "bench-org/repo-#{pair.to_s.rjust(3, "0")}",
          "url" => "https://api.github.com/repos/bench-org/repo-#{pair.to_s.rjust(3, "0")}"
        },
        "payload" => {
          "push_id" => 1_000_000 + index,
          "ref" => "refs/heads/main",
          "head" => format("%040x", index + 1),
          "before" => format("%040x", index)
        }
      }
    end
  end

  def active_queue_depth
    PipelineJob.where(status: PipelineJob::ACTIVE_STATUSES).count
  end

  def percentile(values, percentile)
    return 0.0 if values.empty?

    sorted = values.sort
    rank = ((percentile / 100.0) * (sorted.length - 1)).round
    sorted.fetch(rank).round(1)
  end

  def reset_data!
    [
      PipelineJob,
      GithubPushEvent,
      GithubRepository,
      GithubActor,
      GithubEventRejection,
      ObjectBlob,
      GithubFeedCursor
    ].each(&:delete_all)
  end

  def silence_logs
    original_level = Rails.logger.level
    Rails.logger.level = Logger::UNKNOWN
    yield
  ensure
    Rails.logger.level = original_level
  end
end

PipelineBenchmark.new.call
