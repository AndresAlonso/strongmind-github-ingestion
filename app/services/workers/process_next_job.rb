module Workers
  class ProcessNextJob
    class UnsupportedJob < StandardError; end

    def initialize(
      client: Github::Client.new,
      object_store: Storage::ObjectStore.new,
      actor_ttl: ENV.fetch("GITHUB_ACTOR_TTL_HOURS", 24).to_i.hours,
      repository_ttl: ENV.fetch("GITHUB_REPOSITORY_TTL_HOURS", 6).to_i.hours
    )
      @client = client
      @object_store = object_store
      @actor_ttl = actor_ttl
      @repository_ttl = repository_ttl
    end

    def call
      job = PipelineJob.claim_next!(lease_seconds: 60)
      return false if job.blank?

      process_job(job)
      true
    end

    private

    attr_reader :client, :object_store
    attr_reader :actor_ttl, :repository_ttl

    def process_job(job)
      Observability::EventLogger.info("worker.job_started", job_id: job.id, job_type: job.job_type)

      case job.job_type
      when "enrich_actor"
        process_actor(job)
      when "enrich_repository"
        process_repository(job)
      when "fetch_avatar"
        process_avatar(job)
      else
        raise UnsupportedJob, "Unsupported job type #{job.job_type}"
      end

      job.complete!
      Observability::EventLogger.info("worker.job_completed", job_id: job.id, job_type: job.job_type)
    rescue UnsupportedJob, Github::NonRetryableResponse => error
      dead_letter!(job, error)
    rescue StandardError => error
      retry_or_dead_letter!(job, error)
    end

    def process_actor(job)
      url = job_url(job)
      existing_actor = GithubActor.find_by(api_url: url)
      response = fetch_enrichment_response(url:, etag: existing_actor&.etag)

      actor =
        if response.not_modified?
          raise Github::NonRetryableResponse, "Received 304 for uncached actor #{url}" if existing_actor.blank?

          refresh_cached_record!(existing_actor, ttl: actor_ttl)
        else
          upsert_actor!(response.body, etag: response.etag)
        end

      Ingest::RefreshPushEventStatuses.new(actor_api_url: actor.api_url).call
      enqueue_avatar_job(actor) if object_store.enabled? && actor.avatar_url.present?
    end

    def process_repository(job)
      url = job_url(job)
      existing_repository = GithubRepository.find_by(api_url: url)
      response = fetch_enrichment_response(url:, etag: existing_repository&.etag)

      repository =
        if response.not_modified?
          raise Github::NonRetryableResponse, "Received 304 for uncached repository #{url}" if existing_repository.blank?

          refresh_cached_record!(existing_repository, ttl: repository_ttl)
        else
          upsert_repository!(response.body, etag: response.etag)
        end

      Ingest::RefreshPushEventStatuses.new(repo_api_url: repository.api_url).call
    end

    def process_avatar(job)
      actor = GithubActor.find_by(api_url: avatar_actor_api_url(job))
      raise Github::NonRetryableResponse, "Missing actor for avatar job" if actor.blank?

      Storage::AvatarFetcher.new(client:, object_store:).call(actor:)
    end

    def enqueue_avatar_job(actor)
      return if actor.avatar_blob&.source_url == actor.avatar_url

      PipelineJob.enqueue_unique!(
        job_type: "fetch_avatar",
        resource_key: actor.api_url,
        payload: { "actor_api_url" => actor.api_url }
      )
    end

    def upsert_actor!(payload, etag:)
      actor = GithubActor.find_or_initialize_by(api_url: payload.fetch("url"))
      actor.assign_attributes(
        github_actor_id: payload["id"],
        login: payload["login"],
        display_login: payload["name"] || payload["login"],
        avatar_url: payload["avatar_url"],
        html_url: payload["html_url"],
        actor_type: payload["type"],
        site_admin: payload["site_admin"],
        etag:,
        fetched_at: Time.current,
        refresh_after: Time.current + actor_ttl,
        raw_payload: payload
      )
      actor.save!
      actor
    end

    def upsert_repository!(payload, etag:)
      repository = GithubRepository.find_or_initialize_by(api_url: payload.fetch("url"))
      repository.assign_attributes(
        github_repository_id: payload["id"],
        full_name: payload["full_name"],
        private: payload["private"],
        fork: payload["fork"],
        language: payload["language"],
        default_branch: payload["default_branch"],
        stargazers_count: payload["stargazers_count"],
        watchers_count: payload["watchers_count"],
        forks_count: payload["forks_count"],
        open_issues_count: payload["open_issues_count"],
        archived: payload["archived"],
        disabled: payload["disabled"],
        etag:,
        fetched_at: Time.current,
        refresh_after: Time.current + repository_ttl,
        raw_payload: payload
      )
      repository.save!
      repository
    end

    def job_url(job)
      job.payload.fetch("url")
    end

    def avatar_actor_api_url(job)
      job.payload["actor_api_url"].presence || job_url(job)
    end

    def fetch_enrichment_response(url:, etag:)
      cursor = GithubFeedCursor.public_events
      budget = Github::Budget.new(cursor:)
      raise Github::RateLimited, "GitHub enrichment budget exhausted" unless budget.reserve_enrichment_request!

      response = client.fetch_json(url:, etag:)
      cursor.apply_rate_limit_state!(response, update_next_poll_after: response.rate_limited?)
      raise Github::RateLimited, "GitHub enrichment rate limited" if response.rate_limited?

      response
    end

    def refresh_cached_record!(record, ttl:)
      record.tap do |current_record|
        current_record.update!(fetched_at: Time.current, refresh_after: Time.current + ttl)
      end
    end

    def retry_or_dead_letter!(job, error)
      job.update_column(:attempt_count, [ job.attempt_count - 1, 0 ].max) if error.is_a?(Github::RateLimited)

      unless job.retryable?
        dead_letter!(job, error)
        return
      end

      delay = retry_delay_for(job, error)
      job.reschedule!(delay:, error:)
      Observability::EventLogger.warn(
        "worker.job_rescheduled",
        job_id: job.id,
        delay_seconds: delay,
        error: error.class.name,
        message: error.message
      )
    end

    def retry_delay_for(job, error)
      if error.is_a?(Github::RateLimited)
        [ (Github::Budget.new(cursor: GithubFeedCursor.public_events).retry_at - Time.current).to_i, 1 ].max
      else
        [ 2**job.attempt_count, 60 ].min
      end
    end

    def dead_letter!(job, error)
      job.dead_letter!(error:)
      Observability::EventLogger.error("worker.job_dead_lettered", job_id: job.id, error: error.class.name, message: error.message)
    end
  end
end
