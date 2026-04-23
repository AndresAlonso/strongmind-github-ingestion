class HealthController < ApplicationController
  def show
    ActiveRecord::Base.connection.execute("SELECT 1")
    cursor = GithubFeedCursor.public_events

    render json: {
      service: "strongmind-github-ingestion",
      status: "ok",
      database: "ok",
      source_mode: ENV.fetch("GITHUB_SOURCE_MODE", "live"),
      object_storage_enabled: Storage::ObjectStore.enabled_by_config?,
      object_storage_backend: Storage::ObjectStore.backend_label,
      feed_cursor: {
        last_status: cursor.last_status,
        last_polled_at: cursor.last_polled_at,
        next_poll_after: cursor.next_poll_after,
        rate_limit_remaining: cursor.rate_limit_remaining,
        rate_limit_reset_at: cursor.rate_limit_reset_at
      },
      counts: {
        push_events: GithubPushEvent.count,
        actors: GithubActor.count,
        repositories: GithubRepository.count,
        pending_jobs: PipelineJob.where(status: %w[queued retry_scheduled running]).count,
        dead_lettered_jobs: PipelineJob.where(status: "dead_lettered").count
      }
    }
  rescue StandardError => error
    render json: { status: "error", message: error.message }, status: :service_unavailable
  end
end
