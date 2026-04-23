require "test_helper"

class HomeEndpointTest < ActionDispatch::IntegrationTest
  test "returns reviewer-friendly service metadata" do
    get "/"

    assert_response :success

    payload = JSON.parse(response.body)
    assert_equal "strongmind-github-ingestion", payload.fetch("service")
    assert_equal "s3_compatible", payload.fetch("object_storage_backend")
    assert_equal "/health", payload.fetch("endpoints").fetch("health")
    assert_equal "docker compose run --rm ingest", payload.fetch("reviewer_commands").fetch("ingest")
  end
end
