class GithubEventRejection < ApplicationRecord
  include RequiresRawPayload

  validates :reason, :detected_at, presence: true
end
