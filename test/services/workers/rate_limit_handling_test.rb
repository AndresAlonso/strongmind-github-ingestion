require "test_helper"

module Workers
  class RateLimitHandlingTest < ActiveSupport::TestCase
    RateLimitedResponse = Struct.new(:status, :headers, :body, :url, keyword_init: true) do
      def not_modified?
        false
      end

      def successful?
        false
      end

      def rate_limited?
        true
      end

      def server_error?
        false
      end

      def etag
        nil
      end

      def next_poll_after
        15.minutes.from_now
      end

      def rate_limit_remaining
        0
      end

      def rate_limit_reset_at
        15.minutes.from_now
      end
    end

    RateLimitedClient = Struct.new(:response) do
      def fetch_json(url:, etag: nil)
        response
      end
    end

    test "rate limited jobs are deferred without consuming retry budget" do
      GithubFeedCursor.public_events
      PipelineJob.create!(
        job_type: "enrich_actor",
        resource_key: "https://api.github.com/users/octocat",
        dedupe_key: "enrich_actor:https://api.github.com/users/octocat",
        payload: { "url" => "https://api.github.com/users/octocat" },
        status: "queued",
        available_at: Time.current
      )

      response = RateLimitedResponse.new(
        status: 429,
        headers: {},
        body: { "message" => "rate limited" },
        url: "https://api.github.com/users/octocat"
      )

      assert Workers::ProcessNextJob.new(client: RateLimitedClient.new(response)).call

      job = PipelineJob.first.reload
      assert_equal "retry_scheduled", job.status
      assert_equal 0, job.attempt_count
      assert_operator job.available_at, :>, 10.minutes.from_now
      assert_equal "Github::RateLimited", job.last_error_class
    end
  end
end
