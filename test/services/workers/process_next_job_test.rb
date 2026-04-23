require "test_helper"

module Workers
  class ProcessNextJobTest < ActiveSupport::TestCase
    ResponseClient = Struct.new(:response) do
      def fetch_json(url:, etag: nil)
        response
      end
    end

    FailingClient = Struct.new(:error) do
      def fetch_json(url:, etag: nil)
        raise error
      end
    end

    test "refreshes a cached actor when GitHub returns not modified" do
      url = "https://api.github.com/users/octocat"
      actor = GithubActor.create!(
        api_url: url,
        login: "octocat",
        etag: "\"actor-etag\"",
        fetched_at: 2.days.ago,
        refresh_after: 1.day.ago,
        raw_payload: { "url" => url }
      )
      event = GithubPushEvent.create!(
        github_event_id: "evt_push_001",
        event_type: "PushEvent",
        actor_api_url: url,
        status: "persisted",
        raw_payload: { "id" => "evt_push_001" }
      )
      job = PipelineJob.create!(
        job_type: "enrich_actor",
        resource_key: url,
        dedupe_key: "enrich_actor:#{url}",
        payload: { "url" => url },
        status: "queued",
        available_at: Time.current
      )

      response = github_response(
        status: 304,
        headers: {
          "etag" => "\"actor-etag\"",
          "x-ratelimit-remaining" => "55",
          "x-ratelimit-reset" => 1.hour.from_now.to_i.to_s
        },
        body: nil,
        url:
      )

      assert ProcessNextJob.new(client: ResponseClient.new(response), actor_ttl: 2.hours).call

      assert_equal "completed", job.reload.status
      assert_operator actor.reload.refresh_after, :>, 90.minutes.from_now
      assert_equal "enriched", event.reload.status
    end

    test "dead letters unsupported jobs" do
      job = PipelineJob.create!(
        job_type: "mystery_job",
        resource_key: "mystery",
        dedupe_key: "mystery:mystery",
        payload: { "url" => "https://example.test/mystery" },
        status: "queued",
        available_at: Time.current
      )

      assert ProcessNextJob.new.call

      assert_equal "dead_lettered", job.reload.status
      assert_equal "Workers::ProcessNextJob::UnsupportedJob", job.last_error_class
    end

    test "upserts repositories and refreshes linked push events" do
      url = "https://api.github.com/repos/octo-org/hello-world"
      event = GithubPushEvent.create!(
        github_event_id: "evt_push_repo_001",
        event_type: "PushEvent",
        repo_api_url: url,
        status: "persisted",
        raw_payload: { "id" => "evt_push_repo_001" }
      )
      job = PipelineJob.create!(
        job_type: "enrich_repository",
        resource_key: url,
        dedupe_key: "enrich_repository:#{url}",
        payload: { "url" => url },
        status: "queued",
        available_at: Time.current
      )
      response = github_response(
        status: 200,
        headers: {
          "etag" => "\"repo-etag\"",
          "x-ratelimit-remaining" => "54",
          "x-ratelimit-reset" => 1.hour.from_now.to_i.to_s
        },
        body: {
          "id" => 424242,
          "url" => url,
          "full_name" => "octo-org/hello-world",
          "private" => false,
          "fork" => false,
          "language" => "Ruby",
          "default_branch" => "main",
          "stargazers_count" => 5,
          "watchers_count" => 5,
          "forks_count" => 2,
          "open_issues_count" => 1,
          "archived" => false,
          "disabled" => false
        },
        url:
      )

      assert ProcessNextJob.new(client: ResponseClient.new(response), repository_ttl: 6.hours).call

      repository = GithubRepository.find_by!(api_url: url)
      assert_equal "completed", job.reload.status
      assert_equal "octo-org/hello-world", repository.full_name
      assert_equal "\"repo-etag\"", repository.etag
      assert_equal "enriched", event.reload.status
    end

    test "reschedules retryable failures with exponential backoff" do
      job = PipelineJob.create!(
        job_type: "enrich_actor",
        resource_key: "https://api.github.com/users/octocat",
        dedupe_key: "enrich_actor:https://api.github.com/users/octocat",
        payload: { "url" => "https://api.github.com/users/octocat" },
        status: "queued",
        available_at: Time.current,
        max_attempts: 3
      )

      assert ProcessNextJob.new(client: FailingClient.new(Github::RequestFailed.new("temporary failure"))).call

      job.reload
      assert_equal "retry_scheduled", job.status
      assert_equal 1, job.attempt_count
      assert_equal "Github::RequestFailed", job.last_error_class
      assert_in_delta 2.seconds.from_now.to_i, job.available_at.to_i, 1
    end

    test "dead letters avatar jobs when the actor is missing" do
      job = PipelineJob.create!(
        job_type: "fetch_avatar",
        resource_key: "https://api.github.com/users/missing",
        dedupe_key: "fetch_avatar:https://api.github.com/users/missing",
        payload: { "url" => "https://api.github.com/users/missing" },
        status: "queued",
        available_at: Time.current
      )

      assert ProcessNextJob.new.call

      assert_equal "dead_lettered", job.reload.status
      assert_equal "Github::NonRetryableResponse", job.last_error_class
    end

    private

    def github_response(status:, headers:, body:, url:)
      Github::Response.new(status:, headers:, body:, url:)
    end
  end
end
