module Ingest
  class PollPublicEvents
    POLLER_LOCK = "github_public_events_poller".freeze

    def initialize(client: Github::Client.new)
      @client = client
    end

    def call(loop_forever: ENV["LOOP"] == "true")
      # The public events feed should have a single active poller to avoid
      # duplicate work and wasteful API traffic.
      Database::AdvisoryLock.with_lock(POLLER_LOCK) do |acquired|
        unless acquired
          Observability::EventLogger.info("ingest.lock_unavailable")
          return
        end

        loop do
          poll_once
          break unless loop_forever

          sleep_until_next_poll
        rescue StandardError => error
          handle_failure(error, loop_forever:)
        end
      end
    end

    private

    attr_reader :client

    def cursor
      @cursor ||= GithubFeedCursor.public_events
    end

    def budget
      @budget ||= Github::Budget.new(cursor:)
    end

    def poll_once
      if cursor.next_poll_after.present? && cursor.next_poll_after.future?
        Observability::EventLogger.info(
          "ingest.skipped_waiting_for_poll_interval",
          next_poll_after: cursor.next_poll_after.iso8601
        )
        return
      end

      unless budget.allow_poll?
        cursor.update!(next_poll_after: budget.retry_at)
        Observability::EventLogger.warn("ingest.skipped_rate_limited", retry_at: budget.retry_at.iso8601)
        return
      end

      Observability::EventLogger.info("ingest.started", etag: cursor.etag)
      response = client.fetch_events(etag: cursor.etag)
      cursor.apply_poll_response!(response)
      events = Array(response.body)

      if response.not_modified?
        Observability::EventLogger.info("ingest.not_modified", next_poll_after: cursor.next_poll_after&.iso8601)
        return
      end

      if response.rate_limited?
        Observability::EventLogger.warn("ingest.rate_limited", retry_at: cursor.next_poll_after&.iso8601)
        return
      end

      processed = process_push_events(events)

      Observability::EventLogger.info(
        "ingest.completed",
        received_count: events.size,
        push_count: processed[:push_count],
        created_count: processed[:created_count],
        duplicate_count: processed[:duplicate_count],
        rejected_count: processed[:rejected_count],
        failed_count: processed[:failed_count],
        next_poll_after: cursor.next_poll_after&.iso8601
      )
    end

    def process_push_events(events)
      push_events = events.select { |event| event["type"] == "PushEvent" }
      counts = { push_count: push_events.size, created_count: 0, duplicate_count: 0, rejected_count: 0, failed_count: 0 }

      push_events.each do |payload|
        result = PersistPushEvent.new(payload).call
        counts[:created_count] += 1 if result[:created]
        counts[:rejected_count] += 1 if result[:rejected]
        counts[:duplicate_count] += 1 if !result[:created] && !result[:rejected]
      rescue StandardError => error
        counts[:failed_count] += 1
        record_processing_failure(payload, error)
        Observability::EventLogger.error(
          "ingest.event_failed",
          github_event_id: payload["id"],
          error: error.class.name,
          message: error.message
        )
      end

      counts
    end

    def sleep_until_next_poll
      cursor.reload
      delay =
        if cursor.next_poll_after.present?
          [ cursor.next_poll_after.to_i - Time.current.to_i, 1 ].max
        else
          60
        end
      sleep(delay)
    end

    def handle_failure(error, loop_forever:)
      cursor.mark_error!(error)
      Observability::EventLogger.error("ingest.failed", error: error.class.name, message: error.message)

      raise if Rails.env.test? || !loop_forever

      sleep(ENV.fetch("INGEST_FAILURE_RETRY_SECONDS", 5).to_i)
    end

    def record_processing_failure(payload, error)
      GithubEventRejection.transaction(requires_new: true) do
        if payload["id"].present?
          GithubEventRejection.find_or_create_by!(github_event_id: payload["id"]) do |rejection|
            rejection.reason = "processing_failed"
            rejection.raw_payload = payload
            rejection.detected_at = Time.current
          end
        else
          GithubEventRejection.create!(
            reason: "processing_failed",
            raw_payload: payload,
            detected_at: Time.current
          )
        end
      end
    rescue StandardError => rejection_error
      Observability::EventLogger.error(
        "ingest.rejection_persist_failed",
        github_event_id: payload["id"],
        error: rejection_error.class.name,
        message: rejection_error.message,
        original_error: error.class.name
      )
    end
  end
end
