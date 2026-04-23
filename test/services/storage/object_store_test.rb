require "test_helper"

module Storage
  class ObjectStoreTest < ActiveSupport::TestCase
    class FakeS3Client
      attr_reader :create_bucket_calls, :delete_calls, :head_bucket_calls, :put_calls

      def initialize(bucket_missing: false, create_bucket_conflict: false)
        @bucket_missing = bucket_missing
        @create_bucket_conflict = create_bucket_conflict
        @bucket_created = false
        @create_bucket_calls = []
        @delete_calls = []
        @head_bucket_calls = []
        @put_calls = []
      end

      def create_bucket(bucket:)
        create_bucket_calls << bucket
        if @create_bucket_conflict
          raise Aws::S3::Errors::BucketAlreadyExists.new(Seahorse::Client::RequestContext.new, "bucket exists")
        end

        @bucket_created = true
      end

      def delete_object(bucket:, key:)
        delete_calls << { bucket:, key: }
      end

      def head_bucket(bucket:)
        head_bucket_calls << bucket
        return unless @bucket_missing && !@bucket_created

        raise Aws::S3::Errors::NotFound.new(Seahorse::Client::RequestContext.new, "missing bucket")
      end

      def put_object(bucket:, key:, body:, content_type:)
        put_calls << { bucket:, key:, body:, content_type: }
      end
    end

    test "upsert_blob! uploads content and persists metadata" do
      client = FakeS3Client.new
      object_store = ObjectStore.new(client:, bucket: "test-bucket", enabled: true)

      blob = object_store.upsert_blob!(
        storage_key: "avatars/octocat/avatar",
        body: "avatar-bytes",
        source_url: "https://example.test/avatar.png",
        etag: "\"avatar-v1\"",
        content_type: "image/png"
      )

      assert_equal 1, client.head_bucket_calls.size
      assert_equal 1, client.put_calls.size
      assert_equal "test-bucket", client.put_calls.first.fetch(:bucket)
      assert_equal "avatars/octocat/avatar", client.put_calls.first.fetch(:key)
      assert_equal blob.id, ObjectBlob.find_by(storage_key: "avatars/octocat/avatar")&.id
      assert_equal Digest::SHA256.hexdigest("avatar-bytes"), blob.content_sha256
      assert_equal "\"avatar-v1\"", blob.etag
      assert_equal "image/png", blob.content_type
      assert blob.referenced
    end

    test "upsert_blob! updates an existing blob without duplicating it" do
      client = FakeS3Client.new
      object_store = ObjectStore.new(client:, bucket: "test-bucket", enabled: true)
      existing_blob = ObjectBlob.create!(
        storage_key: "avatars/octocat/avatar",
        bucket: "test-bucket",
        source_url: "https://example.test/old-avatar.png",
        content_sha256: Digest::SHA256.hexdigest("old-avatar"),
        etag: "\"avatar-v0\"",
        content_type: "image/png",
        byte_size: "old-avatar".bytesize,
        fetched_at: 2.days.ago,
        last_accessed_at: 2.days.ago,
        referenced: false
      )

      blob = object_store.upsert_blob!(
        storage_key: existing_blob.storage_key,
        body: "new-avatar",
        source_url: "https://example.test/new-avatar.png",
        etag: "\"avatar-v2\"",
        content_type: "image/webp"
      )

      assert_equal existing_blob.id, blob.id
      assert_equal 1, ObjectBlob.count
      assert_equal Digest::SHA256.hexdigest("new-avatar"), blob.reload.content_sha256
      assert_equal "https://example.test/new-avatar.png", blob.source_url
      assert_equal "\"avatar-v2\"", blob.etag
      assert_equal "image/webp", blob.content_type
      assert_equal "new-avatar".bytesize, blob.byte_size
      assert blob.referenced
    end

    test "creates the bucket once when the object store starts empty" do
      client = FakeS3Client.new(bucket_missing: true)
      object_store = ObjectStore.new(client:, bucket: "test-bucket", enabled: true)

      object_store.upsert_blob!(
        storage_key: "avatars/octocat/avatar-1",
        body: "avatar-1",
        source_url: "https://example.test/avatar-1.png",
        etag: "\"avatar-1\"",
        content_type: "image/png"
      )
      object_store.upsert_blob!(
        storage_key: "avatars/octocat/avatar-2",
        body: "avatar-2",
        source_url: "https://example.test/avatar-2.png",
        etag: "\"avatar-2\"",
        content_type: "image/png"
      )

      assert_equal [ "test-bucket" ], client.create_bucket_calls
      assert_equal 1, client.head_bucket_calls.size
    end

    test "raises when auto bucket creation is disabled and the bucket is missing" do
      client = FakeS3Client.new(bucket_missing: true)
      object_store = ObjectStore.new(client:, bucket: "test-bucket", enabled: true, auto_create_bucket: false)

      assert_raises Aws::S3::Errors::NotFound do
        object_store.upsert_blob!(
          storage_key: "avatars/octocat/avatar",
          body: "avatar-bytes",
          source_url: "https://example.test/avatar.png",
          etag: "\"avatar-v1\"",
          content_type: "image/png"
        )
      end
    end

    test "raises a configuration error when auto-creation hits an existing aws bucket name" do
      client = FakeS3Client.new(bucket_missing: true, create_bucket_conflict: true)
      object_store = ObjectStore.new(client:, bucket: "test-bucket", enabled: true, auto_create_bucket: true)

      error = assert_raises ObjectStore::BucketConfigurationError do
        object_store.upsert_blob!(
          storage_key: "avatars/octocat/avatar",
          body: "avatar-bytes",
          source_url: "https://example.test/avatar.png",
          etag: "\"avatar-v1\"",
          content_type: "image/png"
        )
      end

      assert_match "disable auto creation", error.message
    end

    test "delete_blob! removes the remote object and the database row" do
      client = FakeS3Client.new
      object_store = ObjectStore.new(client:, bucket: "test-bucket", enabled: true)
      blob = ObjectBlob.create!(
        storage_key: "avatars/octocat/delete-me",
        bucket: "test-bucket",
        source_url: "https://example.test/delete-me.png",
        content_sha256: Digest::SHA256.hexdigest("delete-me"),
        etag: "\"delete-me\"",
        content_type: "image/png",
        byte_size: "delete-me".bytesize,
        fetched_at: Time.current,
        last_accessed_at: Time.current,
        referenced: false
      )

      object_store.delete_blob!(blob)

      assert_equal [ { bucket: "test-bucket", key: "avatars/octocat/delete-me" } ], client.delete_calls
      assert_not ObjectBlob.exists?(blob.id)
    end

    test "does not build an AWS client when storage is disabled" do
      without_object_storage_env do
        object_store = ObjectStore.new(bucket: "test-bucket", enabled: false)

        assert_not object_store.enabled?
      end
    end

    private

    def without_object_storage_env
      keys = %w[
        AWS_ACCESS_KEY_ID
        AWS_SECRET_ACCESS_KEY
        AWS_SESSION_TOKEN
        MINIO_ACCESS_KEY
        MINIO_ENDPOINT
        MINIO_SECRET_KEY
        OBJECT_STORAGE_ACCESS_KEY
        OBJECT_STORAGE_ENDPOINT
        OBJECT_STORAGE_SECRET_KEY
      ]
      original_values = keys.to_h { |key| [ key, ENV[key] ] }
      keys.each { |key| ENV.delete(key) }

      yield
    ensure
      original_values.each do |key, value|
        value.nil? ? ENV.delete(key) : ENV[key] = value
      end
    end
  end
end
