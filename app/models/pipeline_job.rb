class PipelineJob < ApplicationRecord
  QUEUED_STATUSES = %w[queued retry_scheduled].freeze
  ACTIVE_STATUSES = %w[queued retry_scheduled running].freeze
  TERMINAL_STATUSES = %w[completed dead_lettered].freeze
  STATUSES = (ACTIVE_STATUSES + TERMINAL_STATUSES).freeze

  validates :job_type, :resource_key, :dedupe_key, :status, presence: true
  validates :status, inclusion: { in: STATUSES }
  validates :payload, presence: true
  validates :available_at, presence: true
  validates :attempt_count, numericality: { greater_than_or_equal_to: 0, only_integer: true }
  validates :max_attempts, numericality: { greater_than: 0, only_integer: true }

  scope :claimable, lambda {
    where(
      "(status IN (:queued_statuses) AND available_at <= :now) OR (status = :running_status AND leased_until < :now)",
      queued_statuses: QUEUED_STATUSES,
      running_status: "running",
      now: Time.current
    )
  }

  def self.enqueue_unique!(job_type:, resource_key:, payload:, max_attempts: 5, available_at: Time.current)
    dedupe_key = "#{job_type}:#{resource_key}"
    existing_job = find_by(dedupe_key:, status: ACTIVE_STATUSES)
    return existing_job if existing_job.present?

    transaction(requires_new: true) do
      create!(
        job_type:,
        resource_key:,
        dedupe_key:,
        payload:,
        max_attempts:,
        available_at:,
        status: "queued"
      )
    end
  rescue ActiveRecord::RecordNotUnique
    find_by(dedupe_key:, status: ACTIVE_STATUSES)
  end

  def self.claim_next!(lease_seconds: 60)
    transaction do
      job = claimable.order(:available_at, :id).lock("FOR UPDATE SKIP LOCKED").first
      return if job.blank?

      job.update!(
        status: "running",
        leased_until: lease_seconds.seconds.from_now,
        attempt_count: job.attempt_count + 1,
        last_error_class: nil,
        last_error_message: nil
      )
      job
    end
  end

  def complete!
    update!(
      status: "completed",
      leased_until: nil,
      last_error_class: nil,
      last_error_message: nil
    )
  end

  def reschedule!(delay:, error:)
    update!(
      status: "retry_scheduled",
      leased_until: nil,
      available_at: Time.current + delay.to_i,
      last_error_class: error.class.name,
      last_error_message: error.message
    )
  end

  def dead_letter!(error:)
    update!(
      status: "dead_lettered",
      leased_until: nil,
      last_error_class: error.class.name,
      last_error_message: error.message
    )
  end

  def retryable?
    attempt_count < max_attempts
  end
end
