class GithubPushEvent < ApplicationRecord
  include RequiresRawPayload

  STATUSES = %w[persisted enrichment_pending enriched partial_enrichment rejected].freeze

  validates :github_event_id, presence: true, uniqueness: true
  validates :event_type, presence: true
  validates :status, inclusion: { in: STATUSES }

  scope :recent, -> { order(arel_table[:created_at_github].desc.nulls_last, created_at: :desc) }

  def refresh_enrichment_status!
    return if rejected?

    actor_fresh = actor_api_url.blank? || GithubActor.current_for?(actor_api_url)
    repo_fresh = repo_api_url.blank? || GithubRepository.current_for?(repo_api_url)

    update!(
      status: if actor_fresh && repo_fresh
                "enriched"
              elsif actor_fresh || repo_fresh
                "partial_enrichment"
              else
                "enrichment_pending"
              end,
      enriched_at: (actor_fresh && repo_fresh ? Time.current : nil)
    )
  end

  def rejected?
    status == "rejected"
  end
end
