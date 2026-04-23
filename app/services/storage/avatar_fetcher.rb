require "digest"

module Storage
  class AvatarFetcher
    def initialize(client: Github::Client.new, object_store: ObjectStore.new)
      @client = client
      @object_store = object_store
    end

    def call(actor:)
      return unless object_store.enabled?
      return if actor.avatar_url.blank?

      existing_blob = actor.avatar_blob if actor.avatar_blob&.source_url == actor.avatar_url
      response = client.fetch_binary(url: actor.avatar_url, etag: existing_blob&.etag)

      if response.not_modified? && existing_blob.present?
        existing_blob.update!(last_accessed_at: Time.current, referenced: true)
        return existing_blob
      end

      raise Github::RequestFailed, "Avatar download failed with #{response.status}" unless response.successful?

      content_hash = Digest::SHA256.hexdigest(response.body)
      storage_key = "avatars/#{actor.github_actor_id || Digest::SHA256.hexdigest(actor.api_url)[0, 12]}/#{content_hash}"
      blob = ObjectBlob.find_by(storage_key:)
      blob =
        if blob.present?
          refresh_blob_metadata!(
            blob,
            source_url: actor.avatar_url,
            etag: response.etag,
            content_type: response.headers["content-type"] || "application/octet-stream",
            byte_size: response.body.bytesize
          )
        else
          object_store.upsert_blob!(
            storage_key:,
            body: response.body,
            source_url: actor.avatar_url,
            etag: response.etag,
            content_type: response.headers["content-type"] || "application/octet-stream"
          )
        end

      ApplicationRecord.transaction do
        previous_blob = actor.avatar_blob
        actor.update!(avatar_blob: blob)
        blob.update!(referenced: true, last_accessed_at: Time.current)
        mark_unreferenced(previous_blob) if previous_blob.present? && previous_blob != blob
      end

      blob
    end

    private

    attr_reader :client, :object_store

    def refresh_blob_metadata!(blob, source_url:, etag:, content_type:, byte_size:)
      blob.tap do |existing_blob|
        existing_blob.update!(
          source_url:,
          etag:,
          content_type:,
          byte_size:,
          fetched_at: Time.current,
          last_accessed_at: Time.current,
          referenced: true
        )
      end
    end

    def mark_unreferenced(blob)
      return if GithubActor.where(avatar_blob_id: blob.id).exists?

      blob.update!(referenced: false)
    end
  end
end
