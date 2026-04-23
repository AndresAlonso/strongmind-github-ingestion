class GithubRepository < ApplicationRecord
  include RequiresRawPayload

  validates :api_url, presence: true, uniqueness: true

  def stale?
    refresh_after.blank? || refresh_after <= Time.current
  end

  def self.current_for?(api_url)
    repository = find_by(api_url:)
    repository.present? && !repository.stale?
  end
end
