module Ingest
  class PersistPushEvent
    REQUIRED_PUSH_FIELDS = %w[push_id ref head before].freeze
    UNKNOWN_EVENT_TYPE = "unknown".freeze

    def initialize(payload)
      @payload = payload
    end

    def call
      rejection_reason = validate_payload
      rejected = rejection_reason.present?

      return reject_without_event!(reason: rejection_reason) if rejection_reason == "missing_event_id"

      event = GithubPushEvent.find_or_initialize_by(github_event_id: github_event_id)
      created = event.new_record?

      ApplicationRecord.transaction do
        event.assign_attributes(base_attributes.merge(raw_payload: payload))
        apply_event_status(event, rejected:, rejection_reason:)
        event.save!

        Ingest::EnqueueEnrichmentJobs.new(event).call unless rejected
      end

      {
        created:,
        rejected:,
        event:
      }
    end

    private

    attr_reader :payload

    def github_event_id
      payload["id"].to_s
    end

    def base_attributes
      push_payload = payload.fetch("payload", {})
      repo_payload = payload.fetch("repo", {})
      actor_payload = payload.fetch("actor", {})

      {
        event_type: payload["type"].presence || UNKNOWN_EVENT_TYPE,
        public: payload["public"],
        created_at_github: payload["created_at"],
        actor_api_url: actor_payload["url"],
        repo_api_url: repo_payload["url"],
        repository_id: repo_payload["id"],
        repository_name: repo_payload["name"],
        push_id: push_payload["push_id"],
        ref: push_payload["ref"],
        head: push_payload["head"],
        before: push_payload["before"]
      }
    end

    def validate_payload
      return "missing_event_id" if payload["id"].blank?
      return "unexpected_event_type" unless payload["type"] == "PushEvent"

      REQUIRED_PUSH_FIELDS.find do |field|
        payload.dig("payload", field).blank?
      end&.then { |field| "missing_#{field}" }
    end

    def apply_event_status(event, rejected:, rejection_reason:)
      if rejected
        event.status = "rejected"
        event.rejection_reason = rejection_reason
        persist_rejection!(github_event_id: event.github_event_id, reason: rejection_reason)
      else
        event.status = "persisted"
        event.rejection_reason = nil
      end
    end

    def reject_without_event!(reason:)
      persist_rejection!(github_event_id: nil, reason:)

      {
        created: false,
        rejected: true,
        event: nil
      }
    end

    def persist_rejection!(github_event_id:, reason:)
      rejection = if github_event_id.present?
        GithubEventRejection.find_or_initialize_by(github_event_id:)
      else
        GithubEventRejection.new
      end

      rejection.assign_attributes(
        github_event_id:,
        reason:,
        raw_payload: payload,
        detected_at: Time.current
      )
      rejection.save!
    end
  end
end
