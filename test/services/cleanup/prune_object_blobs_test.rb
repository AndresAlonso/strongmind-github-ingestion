require "test_helper"

module Cleanup
  class PruneObjectBlobsTest < ActiveSupport::TestCase
    class FakeObjectStore
      attr_reader :deleted_blob_ids

      def initialize(enabled: true)
        @enabled = enabled
        @deleted_blob_ids = []
      end

      def enabled?
        @enabled
      end

      def delete_blob!(blob)
        deleted_blob_ids << blob.id
        blob.destroy!
      end
    end

    test "deletes only unreferenced blobs older than the retention window" do
      stale_blob = create_blob!(storage_key: "avatars/stale", referenced: false, updated_at: 31.days.ago)
      recent_blob = create_blob!(storage_key: "avatars/recent", referenced: false, updated_at: 2.days.ago)
      referenced_blob = create_blob!(storage_key: "avatars/referenced", referenced: true, updated_at: 60.days.ago)
      object_store = FakeObjectStore.new

      PruneObjectBlobs.new(object_store:, retention_period: 30.days).call

      assert_equal [ stale_blob.id ], object_store.deleted_blob_ids
      assert_not ObjectBlob.exists?(stale_blob.id)
      assert ObjectBlob.exists?(recent_blob.id)
      assert ObjectBlob.exists?(referenced_blob.id)
    end

    test "does nothing when object storage is disabled" do
      stale_blob = create_blob!(storage_key: "avatars/stale-disabled", referenced: false, updated_at: 90.days.ago)
      object_store = FakeObjectStore.new(enabled: false)

      PruneObjectBlobs.new(object_store:, retention_period: 30.days).call

      assert_empty object_store.deleted_blob_ids
      assert ObjectBlob.exists?(stale_blob.id)
    end

    test "reads retention days from environment with a safe default" do
      original_value = ENV["OBJECT_BLOB_RETENTION_DAYS"]
      ENV["OBJECT_BLOB_RETENTION_DAYS"] = "14"
      assert_equal 14.days, PruneObjectBlobs.retention_period

      ENV["OBJECT_BLOB_RETENTION_DAYS"] = "not-a-number"
      assert_equal 30.days, PruneObjectBlobs.retention_period
    ensure
      ENV["OBJECT_BLOB_RETENTION_DAYS"] = original_value
    end

    private

    def create_blob!(storage_key:, referenced:, updated_at:)
      blob = ObjectBlob.create!(
        storage_key:,
        bucket: "test-bucket",
        source_url: "https://example.test/#{storage_key}",
        content_sha256: Digest::SHA256.hexdigest(storage_key),
        etag: "\"#{storage_key}\"",
        content_type: "image/png",
        byte_size: storage_key.bytesize,
        fetched_at: updated_at,
        last_accessed_at: updated_at,
        referenced:
      )
      blob.update_columns(updated_at:, created_at: updated_at)
      blob
    end
  end
end
