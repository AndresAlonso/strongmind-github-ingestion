require "test_helper"

module Ingest
  class PipelineIntegrationTest < ActiveSupport::TestCase
    class FakeS3Client
      attr_reader :put_calls

      def initialize
        @put_calls = []
      end

      def head_bucket(bucket:)
      end

      def put_object(bucket:, key:, body:, content_type:)
        put_calls << { bucket:, key:, body:, content_type: }
      end

      def delete_object(bucket:, key:)
      end
    end

    test "ingests and enriches push events in fixture mode" do
      Ingest::PollPublicEvents.new.call

      assert_equal 1, GithubPushEvent.count
      assert_equal 2, PipelineJob.where(status: "queued").count
      cursor = GithubFeedCursor.public_events.reload
      last_polled_at = cursor.last_polled_at

      assert Workers::ProcessNextJob.new.call
      assert Workers::ProcessNextJob.new.call

      event = GithubPushEvent.find_by!(github_event_id: "evt_push_001")

      assert_equal "enriched", event.reload.status
      assert_equal 1, GithubActor.count
      assert_equal 1, GithubRepository.count
      assert_equal "octocat", GithubActor.first.login
      assert_equal "octo-org/hello-world", GithubRepository.first.full_name
      assert_equal 2, PipelineJob.where(status: "completed").count
      assert_equal last_polled_at, cursor.reload.last_polled_at
    end

    test "ingests, enriches, and stores an avatar when object storage is enabled" do
      client = Github::Client.new(source_mode: "fixture")
      object_store = Storage::ObjectStore.new(client: FakeS3Client.new, bucket: "test-bucket", enabled: true)

      Ingest::PollPublicEvents.new(client:).call

      assert_equal 2, PipelineJob.where(status: "queued").count
      assert Workers::ProcessNextJob.new(client:, object_store:).call
      assert Workers::ProcessNextJob.new(client:, object_store:).call
      assert Workers::ProcessNextJob.new(client:, object_store:).call

      actor = GithubActor.find_by!(api_url: "https://api.github.com/users/octocat")

      assert_equal 1, ObjectBlob.count
      assert_equal 3, PipelineJob.where(status: "completed").count
      assert_equal 0, PipelineJob.where(status: %w[queued retry_scheduled running]).count
      assert_equal actor.avatar_blob_id, ObjectBlob.first.id
      assert_equal 1, object_store.send(:client).put_calls.size
    end

    test "re-ingesting the same payload is idempotent after restart" do
      Ingest::PollPublicEvents.new.call
      assert Workers::ProcessNextJob.new.call
      assert Workers::ProcessNextJob.new.call

      GithubFeedCursor.public_events.update!(next_poll_after: 1.second.ago)

      Ingest::PollPublicEvents.new.call

      assert_equal 1, GithubPushEvent.count
      assert_equal 1, GithubActor.count
      assert_equal 1, GithubRepository.count
      assert_equal 2, PipelineJob.where(status: "completed").count
      assert_equal 0, PipelineJob.where(status: %w[queued retry_scheduled running]).count
      assert_equal "enriched", GithubPushEvent.find_by!(github_event_id: "evt_push_001").status
    end
  end
end
