require "test_helper"

module Storage
  class AvatarFetcherTest < ActiveSupport::TestCase
    BinaryResponse = Struct.new(:status, :headers, :body, :url, keyword_init: true) do
      def not_modified?
        false
      end

      def successful?
        true
      end

      def etag
        headers["etag"]
      end
    end

    BinaryClient = Struct.new(:response) do
      def fetch_binary(url:, etag: nil)
        response
      end
    end

    class MemoryObjectStore
      attr_reader :uploaded_keys

      def initialize
        @uploaded_keys = []
      end

      def enabled?
        true
      end

      def upsert_blob!(storage_key:, body:, source_url:, etag:, content_type:)
        uploaded_keys << storage_key

        blob = ObjectBlob.find_or_initialize_by(storage_key:)
        blob.assign_attributes(
          bucket: "test-bucket",
          source_url:,
          content_sha256: Digest::SHA256.hexdigest(body),
          etag:,
          content_type:,
          byte_size: body.bytesize,
          fetched_at: Time.current,
          last_accessed_at: Time.current,
          referenced: true
        )
        blob.save!
        blob
      end
    end

    NotModifiedResponse = Struct.new(:status, :headers, :body, :url, keyword_init: true) do
      def not_modified?
        true
      end

      def successful?
        false
      end

      def etag
        headers["etag"]
      end
    end

    FailedResponse = Struct.new(:status, :headers, :body, :url, keyword_init: true) do
      def not_modified?
        false
      end

      def successful?
        false
      end

      def etag
        headers["etag"]
      end
    end

    test "stores avatar references durably" do
      actor = GithubActor.create!(
        api_url: "https://api.github.com/users/octocat",
        login: "octocat",
        avatar_url: "https://avatars.githubusercontent.com/u/583231?v=4",
        raw_payload: { "source" => "test" }
      )

      response = BinaryResponse.new(
        status: 200,
        headers: { "etag" => "\"avatar-test\"", "content-type" => "application/octet-stream" },
        body: "avatar-bytes",
        url: actor.avatar_url
      )
      object_store = MemoryObjectStore.new

      blob = Storage::AvatarFetcher.new(
        client: BinaryClient.new(response),
        object_store:
      ).call(actor:)

      assert blob.present?
      assert_equal blob.id, actor.reload.avatar_blob_id
      assert_equal actor.avatar_url, blob.source_url
    end

    test "reuses an existing blob and refreshes its metadata" do
      actor = GithubActor.create!(
        api_url: "https://api.github.com/users/octocat",
        login: "octocat",
        avatar_url: "https://avatars.githubusercontent.com/u/583231?v=4",
        github_actor_id: 583231,
        raw_payload: { "source" => "test" }
      )
      response = BinaryResponse.new(
        status: 200,
        headers: { "etag" => "\"avatar-test\"", "content-type" => "image/webp" },
        body: "avatar-bytes",
        url: actor.avatar_url
      )
      expected_storage_key =
        "avatars/#{actor.github_actor_id || Digest::SHA256.hexdigest(actor.api_url)[0, 12]}/#{Digest::SHA256.hexdigest(response.body)}"
      existing_blob = ObjectBlob.create!(
        storage_key: expected_storage_key,
        bucket: "test-bucket",
        source_url: "https://old.example/avatar.png",
        content_sha256: Digest::SHA256.hexdigest(response.body),
        etag: "\"old-avatar\"",
        content_type: "image/png",
        byte_size: 1,
        fetched_at: 2.days.ago,
        last_accessed_at: 2.days.ago,
        referenced: false
      )

      object_store = MemoryObjectStore.new

      blob = Storage::AvatarFetcher.new(
        client: BinaryClient.new(response),
        object_store:
      ).call(actor:)

      assert_equal(
        existing_blob.id,
        blob.id,
        "expected existing blob reuse, got #{blob.id} with uploads=#{object_store.uploaded_keys.inspect}"
      )
      assert_empty object_store.uploaded_keys, "expected no object-store upload, got #{object_store.uploaded_keys.inspect}"
      assert_equal actor.avatar_url, blob.reload.source_url
      assert_equal "\"avatar-test\"", blob.etag
      assert_equal "image/webp", blob.content_type
      assert_equal "avatar-bytes".bytesize, blob.byte_size
      assert blob.referenced
    end

    test "touches an unchanged cached blob when GitHub returns not modified" do
      actor = GithubActor.create!(
        api_url: "https://api.github.com/users/octocat",
        login: "octocat",
        avatar_url: "https://avatars.githubusercontent.com/u/583231?v=4",
        raw_payload: { "source" => "test" }
      )
      blob = ObjectBlob.create!(
        storage_key: "avatars/583231/existing",
        bucket: "test-bucket",
        source_url: actor.avatar_url,
        content_sha256: Digest::SHA256.hexdigest("avatar-bytes"),
        etag: "\"avatar-test\"",
        content_type: "image/png",
        byte_size: "avatar-bytes".bytesize,
        fetched_at: 2.days.ago,
        last_accessed_at: 2.days.ago,
        referenced: false
      )
      actor.update!(avatar_blob: blob)

      response = NotModifiedResponse.new(
        status: 304,
        headers: { "etag" => "\"avatar-test\"" },
        body: nil,
        url: actor.avatar_url
      )
      object_store = MemoryObjectStore.new

      returned_blob = Storage::AvatarFetcher.new(
        client: BinaryClient.new(response),
        object_store:
      ).call(actor:)

      assert_equal blob.id, returned_blob.id
      assert_empty object_store.uploaded_keys
      assert returned_blob.reload.referenced
      assert_operator returned_blob.last_accessed_at, :>, 1.minute.ago
    end

    test "raises when GitHub returns a failed avatar download" do
      actor = GithubActor.create!(
        api_url: "https://api.github.com/users/octocat",
        login: "octocat",
        avatar_url: "https://avatars.githubusercontent.com/u/583231?v=4",
        raw_payload: { "source" => "test" }
      )
      response = FailedResponse.new(
        status: 502,
        headers: { "etag" => "\"avatar-failed\"" },
        body: "bad-gateway",
        url: actor.avatar_url
      )

      error = assert_raises(Github::RequestFailed) do
        Storage::AvatarFetcher.new(client: BinaryClient.new(response), object_store: MemoryObjectStore.new).call(actor:)
      end

      assert_match "Avatar download failed with 502", error.message
      assert_equal 0, ObjectBlob.count
    end
  end
end
