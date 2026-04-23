class ObjectBlob < ApplicationRecord
  has_many :github_actors, foreign_key: :avatar_blob_id, dependent: :nullify

  validates :storage_key, :bucket, :source_url, :content_sha256, presence: true
  validates :storage_key, uniqueness: true
end
