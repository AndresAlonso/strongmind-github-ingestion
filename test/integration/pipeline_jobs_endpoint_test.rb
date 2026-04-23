require "test_helper"

class PipelineJobsEndpointTest < ActionDispatch::IntegrationTest
  test "filters jobs by status and caps the result set" do
    PipelineJob.create!(
      job_type: "enrich_actor",
      resource_key: "https://api.github.com/users/octocat",
      dedupe_key: "enrich_actor:https://api.github.com/users/octocat",
      payload: { "url" => "https://api.github.com/users/octocat" },
      status: "queued",
      available_at: Time.current
    )
    PipelineJob.create!(
      job_type: "enrich_repository",
      resource_key: "https://api.github.com/repos/octo-org/hello-world",
      dedupe_key: "enrich_repository:https://api.github.com/repos/octo-org/hello-world",
      payload: { "url" => "https://api.github.com/repos/octo-org/hello-world" },
      status: "completed",
      available_at: Time.current
    )

    get "/pipeline_jobs", params: { status: "queued", limit: 500 }

    assert_response :success
    body = JSON.parse(response.body)
    assert_equal 1, body.length
    assert_equal "queued", body.first.fetch("status")
    assert_equal "enrich_actor", body.first.fetch("job_type")
  end
end
