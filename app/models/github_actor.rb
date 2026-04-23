class GithubActor < ApplicationRecord
  include RequiresRawPayload

  belongs_to :avatar_blob, class_name: "ObjectBlob", optional: true

  validates :api_url, presence: true, uniqueness: true

  def stale?
    refresh_after.blank? || refresh_after <= Time.current
  end

  def self.current_for?(api_url)
    actor = find_by(api_url:)
    actor.present? && !actor.stale?
  end
end
