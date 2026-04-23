require "test_helper"

module Ingest
  class PersistPushEventTest < ActiveSupport::TestCase
    test "rejects malformed push events without enqueueing work" do
      payload = {
        "id" => "evt_push_rejected",
        "type" => "PushEvent",
        "created_at" => "2026-04-18T00:00:00Z",
        "actor" => { "url" => "https://api.github.com/users/octocat" },
        "repo" => { "id" => 1001, "name" => "octo-org/hello-world", "url" => "https://api.github.com/repos/octo-org/hello-world" },
        "payload" => {
          "push_id" => 9001001,
          "ref" => "refs/heads/main",
          "before" => "89abcdef0123456789abcdef0123456789abcdef"
        }
      }

      result = PersistPushEvent.new(payload).call

      assert result.fetch(:rejected)
      assert_equal 1, GithubPushEvent.count
      assert_equal "rejected", GithubPushEvent.first.status
      assert_equal "missing_head", GithubPushEvent.first.rejection_reason
      assert_equal 1, GithubEventRejection.count
      assert_equal 0, PipelineJob.count
    end

    test "rejects events missing an id without creating a push event row" do
      payload = {
        "type" => "PushEvent",
        "created_at" => "2026-04-18T00:00:00Z",
        "actor" => { "url" => "https://api.github.com/users/octocat" },
        "repo" => { "id" => 1001, "name" => "octo-org/hello-world", "url" => "https://api.github.com/repos/octo-org/hello-world" },
        "payload" => {
          "push_id" => 9001001,
          "ref" => "refs/heads/main",
          "head" => "0123456789abcdef0123456789abcdef01234567",
          "before" => "89abcdef0123456789abcdef0123456789abcdef"
        }
      }

      result = PersistPushEvent.new(payload).call

      assert result.fetch(:rejected)
      refute result.fetch(:created)
      assert_nil result.fetch(:event)
      assert_equal 0, GithubPushEvent.count
      assert_equal 1, GithubEventRejection.count
      assert_equal "missing_event_id", GithubEventRejection.first.reason
      assert_equal 0, PipelineJob.count
    end

    test "preserves the actual unexpected event type when rejecting it" do
      payload = {
        "id" => "evt_unexpected_type",
        "type" => "WatchEvent",
        "created_at" => "2026-04-18T00:00:00Z",
        "actor" => { "url" => "https://api.github.com/users/octocat" },
        "repo" => { "id" => 1001, "name" => "octo-org/hello-world", "url" => "https://api.github.com/repos/octo-org/hello-world" },
        "payload" => {
          "push_id" => 9001001,
          "ref" => "refs/heads/main",
          "head" => "0123456789abcdef0123456789abcdef01234567",
          "before" => "89abcdef0123456789abcdef0123456789abcdef"
        }
      }

      result = PersistPushEvent.new(payload).call

      assert result.fetch(:rejected)
      assert_equal "WatchEvent", GithubPushEvent.first.event_type
      assert_equal "unexpected_event_type", GithubPushEvent.first.rejection_reason
      assert_equal 0, PipelineJob.count
    end
  end
end
