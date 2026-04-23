require "test_helper"

module Ingest
  class PollPublicEventsTest < ActiveSupport::TestCase
    FailingClient = Struct.new(:error) do
      def fetch_events(etag: nil)
        raise error
      end
    end

    ResponseClient = Struct.new(:response) do
      def fetch_events(etag: nil)
        response
      end
    end

    class UnexpectedClient
      attr_reader :calls

      def initialize
        @calls = 0
      end

      def fetch_events(etag: nil)
        @calls += 1
        raise "fetch_events should not have been called"
      end
    end

    class FailingPersistor
      def call
        raise StandardError, "simulated event failure"
      end
    end

    test "records cursor errors and raises in test mode for unexpected failures" do
      error = Github::RequestFailed.new("GitHub request to https://api.github.com/events failed with status 500")

      assert_raises(Github::RequestFailed) do
        PollPublicEvents.new(client: FailingClient.new(error)).call
      end

      cursor = GithubFeedCursor.public_events.reload
      assert_equal "Github::RequestFailed", cursor.last_error_class
      assert_match "failed with status 500", cursor.last_error_message
    end

    test "skips polling while the next poll time is still in the future" do
      cursor = GithubFeedCursor.public_events
      cursor.update!(next_poll_after: 5.minutes.from_now)
      client = UnexpectedClient.new

      PollPublicEvents.new(client:).call

      assert_equal 0, client.calls
      assert_nil cursor.reload.last_status
    end

    test "returns immediately when another poller already holds the advisory lock" do
      client = UnexpectedClient.new
      advisory_lock_singleton = Database::AdvisoryLock.singleton_class

      advisory_lock_singleton.alias_method :__test_original_with_lock, :with_lock
      advisory_lock_singleton.define_method(:with_lock) do |_name, &block|
        block.call(false)
      end

      PollPublicEvents.new(client:).call

      assert_equal 0, client.calls
      assert_equal 0, GithubPushEvent.count
    ensure
      advisory_lock_singleton.alias_method :with_lock, :__test_original_with_lock
      advisory_lock_singleton.remove_method :__test_original_with_lock
    end

    test "records not modified responses without processing events" do
      response = github_response(
        status: 304,
        headers: {
          "etag" => "\"public-events-etag\"",
          "x-poll-interval" => "90",
          "x-ratelimit-remaining" => "59",
          "x-ratelimit-reset" => 1.hour.from_now.to_i.to_s
        }
      )

      PollPublicEvents.new(client: ResponseClient.new(response)).call

      cursor = GithubFeedCursor.public_events.reload
      assert_equal 304, cursor.last_status
      assert_equal "\"public-events-etag\"", cursor.etag
      assert_in_delta 90, cursor.next_poll_after - Time.current, 5
      assert_equal 0, GithubPushEvent.count
    end

    test "records rate-limited responses and defers the next poll" do
      reset_at = 15.minutes.from_now
      response = github_response(
        status: 403,
        headers: {
          "x-ratelimit-remaining" => "0",
          "x-ratelimit-reset" => reset_at.to_i.to_s
        },
        body: { "message" => "rate limited" }
      )

      PollPublicEvents.new(client: ResponseClient.new(response)).call

      cursor = GithubFeedCursor.public_events.reload
      assert_equal 403, cursor.last_status
      assert_in_delta reset_at.to_i, cursor.next_poll_after.to_i, 2
      assert_equal 0, GithubPushEvent.count
    end

    test "continues processing the batch when one event fails" do
      ok_payload, = fixture_events
      failing_payload = ok_payload.deep_dup
      failing_payload["id"] = "evt_push_fail_001"

      response = github_response(
        status: 200,
        headers: {
          "etag" => "\"batch-etag\"",
          "x-poll-interval" => "60",
          "x-ratelimit-remaining" => "58",
          "x-ratelimit-reset" => 1.hour.from_now.to_i.to_s
        },
        body: [ ok_payload, failing_payload ]
      )

      log_output = StringIO.new
      original_logger = Rails.logger
      persist_push_event_class = PersistPushEvent.singleton_class

      begin
        Rails.logger = ActiveSupport::Logger.new(log_output)
        persist_push_event_class.alias_method :__test_original_new, :new
        persist_push_event_class.define_method(:new) do |payload|
          payload["id"] == "evt_push_fail_001" ? FailingPersistor.new : __test_original_new(payload)
        end

        begin
          PollPublicEvents.new(client: ResponseClient.new(response)).call
        ensure
          persist_push_event_class.alias_method :new, :__test_original_new
          persist_push_event_class.remove_method :__test_original_new
        end
      ensure
        Rails.logger = original_logger
      end

      completed_payload = log_output.string.each_line.filter_map do |line|
        JSON.parse(line)
      rescue JSON::ParserError
        nil
      end.find { |entry| entry["event"] == "ingest.completed" }

      assert_equal 1, GithubPushEvent.count
      assert GithubEventRejection.exists?(github_event_id: "evt_push_fail_001")
      assert_equal 1, completed_payload["created_count"]
      assert_equal 1, completed_payload["failed_count"]
      assert_equal 0, completed_payload["duplicate_count"]
      assert_equal 0, completed_payload["rejected_count"]
    end

    private

    def github_response(status:, headers:, body: nil)
      Github::Response.new(status:, headers:, body:, url: Github::Client::EVENTS_URL)
    end

    def fixture_events
      @fixture_events ||= JSON.parse(Rails.root.join("test/fixtures/github/events.json").read)
    end
  end
end
