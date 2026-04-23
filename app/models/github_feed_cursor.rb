class GithubFeedCursor < ApplicationRecord
  PUBLIC_EVENTS_NAME = "public_events".freeze

  validates :name, presence: true, uniqueness: true

  def self.public_events
    find_or_create_by!(name: PUBLIC_EVENTS_NAME)
  end

  def apply_poll_response!(response)
    update!(
      etag: response.etag.presence || etag,
      last_status: response.status,
      last_polled_at: Time.current,
      next_poll_after: response.next_poll_after || 1.minute.from_now,
      rate_limit_remaining: response.rate_limit_remaining.nil? ? rate_limit_remaining : response.rate_limit_remaining,
      rate_limit_reset_at: response.rate_limit_reset_at || rate_limit_reset_at,
      last_error_class: nil,
      last_error_message: nil
    )
  end

  # Enrichment requests share the same GitHub rate budget, but they should not
  # overwrite the feed poll timestamp or last poll status shown to operators.
  def apply_rate_limit_state!(response, update_next_poll_after: false)
    attributes = {
      rate_limit_remaining: response.rate_limit_remaining.nil? ? rate_limit_remaining : response.rate_limit_remaining,
      rate_limit_reset_at: response.rate_limit_reset_at || rate_limit_reset_at,
      last_error_class: nil,
      last_error_message: nil
    }

    if update_next_poll_after
      attributes[:next_poll_after] = response.next_poll_after || next_poll_after
    end

    update!(attributes)
  end

  def mark_error!(error)
    update!(
      last_error_class: error.class.name,
      last_error_message: error.message
    )
  end
end
