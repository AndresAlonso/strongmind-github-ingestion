require "test_helper"

class PushEventsEndpointTest < ActionDispatch::IntegrationTest
  test "lists recent push events and exposes raw payload on the detail endpoint" do
    GithubPushEvent.create!(
      github_event_id: "evt_push_old",
      event_type: "PushEvent",
      status: "persisted",
      raw_payload: { "id" => "evt_push_old" },
      created_at_github: 2.hours.ago
    )
    GithubPushEvent.create!(
      github_event_id: "evt_push_new",
      event_type: "PushEvent",
      status: "enriched",
      raw_payload: { "id" => "evt_push_new", "payload" => { "push_id" => 123 } },
      created_at_github: 1.hour.ago
    )
    GithubPushEvent.create!(
      github_event_id: "evt_push_missing_created_at",
      event_type: "PushEvent",
      status: "persisted",
      raw_payload: { "id" => "evt_push_missing_created_at" },
      created_at_github: nil
    )

    get "/push_events", params: { limit: 1 }

    assert_response :success
    body = JSON.parse(response.body)
    assert_equal 1, body.length
    assert_equal "evt_push_new", body.first.fetch("github_event_id")
    assert_not body.first.key?("raw_payload")

    get "/push_events/evt_push_new"

    assert_response :success
    body = JSON.parse(response.body)
    assert_equal "evt_push_new", body.fetch("github_event_id")
    assert_equal 123, body.fetch("raw_payload").fetch("payload").fetch("push_id")
  end
end
