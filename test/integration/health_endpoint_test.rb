require "test_helper"

class HealthEndpointTest < ActionDispatch::IntegrationTest
  test "returns service health and summary counts" do
    get "/health"

    assert_response :success

    payload = JSON.parse(response.body)
    assert_equal "strongmind-github-ingestion", payload.fetch("service")
    assert_equal "ok", payload.fetch("status")
    assert_equal "s3_compatible", payload.fetch("object_storage_backend")
    assert payload.fetch("counts").key?("push_events")
  end
end
