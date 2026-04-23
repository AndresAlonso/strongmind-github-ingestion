require "test_helper"

class PipelineJobTest < ActiveSupport::TestCase
  test "enqueue_unique returns the active job without aborting the surrounding transaction" do
    first_job = nil
    second_job = nil

    ApplicationRecord.transaction do
      first_job = PipelineJob.enqueue_unique!(
        job_type: "enrich_actor",
        resource_key: "https://api.github.com/users/octocat",
        payload: { "url" => "https://api.github.com/users/octocat" }
      )

      second_job = PipelineJob.enqueue_unique!(
        job_type: "enrich_actor",
        resource_key: "https://api.github.com/users/octocat",
        payload: { "url" => "https://api.github.com/users/octocat" }
      )
    end

    assert_equal first_job.id, second_job.id
    assert_equal 1, PipelineJob.count
  end

  test "claim_next claims the earliest available queued job first" do
    later_job = PipelineJob.create!(
      job_type: "enrich_repository",
      resource_key: "https://api.github.com/repos/octo-org/hello-world",
      dedupe_key: "enrich_repository:https://api.github.com/repos/octo-org/hello-world",
      payload: { "url" => "https://api.github.com/repos/octo-org/hello-world" },
      status: "queued",
      available_at: 2.minutes.from_now
    )
    earlier_job = PipelineJob.create!(
      job_type: "enrich_actor",
      resource_key: "https://api.github.com/users/octocat",
      dedupe_key: "enrich_actor:https://api.github.com/users/octocat",
      payload: { "url" => "https://api.github.com/users/octocat" },
      status: "queued",
      available_at: 1.minute.ago
    )

    claimed_job = PipelineJob.claim_next!

    assert_equal earlier_job.id, claimed_job.id
    assert_equal "running", claimed_job.status
    assert_nil claimed_job.last_error_class
    assert_equal "queued", later_job.reload.status
  end

  test "claim_next reclaims expired running jobs and clears stale error metadata" do
    job = PipelineJob.create!(
      job_type: "enrich_actor",
      resource_key: "https://api.github.com/users/octocat",
      dedupe_key: "enrich_actor:https://api.github.com/users/octocat",
      payload: { "url" => "https://api.github.com/users/octocat" },
      status: "running",
      available_at: 10.minutes.ago,
      leased_until: 1.minute.ago,
      attempt_count: 2,
      last_error_class: "Github::RateLimited",
      last_error_message: "rate limited"
    )

    claimed_job = PipelineJob.claim_next!

    assert_equal job.id, claimed_job.id
    assert_equal "running", claimed_job.status
    assert_equal 3, claimed_job.attempt_count
    assert_nil claimed_job.last_error_class
    assert_nil claimed_job.last_error_message
  end
end
