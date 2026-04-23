require "test_helper"

module Ingest
  class RefreshPushEventStatusesTest < ActiveSupport::TestCase
    test "refreshes matching actor rows in a set-based update" do
      actor_url = "https://api.github.com/users/octocat"
      other_actor_url = "https://api.github.com/users/monalisa"
      fresh_repo_url = "https://api.github.com/repos/octo-org/fresh"
      stale_repo_url = "https://api.github.com/repos/octo-org/stale"

      GithubActor.create!(
        api_url: actor_url,
        login: "octocat",
        refresh_after: 2.hours.from_now,
        raw_payload: { "url" => actor_url }
      )
      GithubRepository.create!(
        api_url: fresh_repo_url,
        full_name: "octo-org/fresh",
        refresh_after: 2.hours.from_now,
        raw_payload: { "url" => fresh_repo_url }
      )

      enriched = GithubPushEvent.create!(
        github_event_id: "evt_enriched",
        event_type: "PushEvent",
        actor_api_url: actor_url,
        repo_api_url: fresh_repo_url,
        status: "persisted",
        raw_payload: { "id" => "evt_enriched" }
      )
      partial = GithubPushEvent.create!(
        github_event_id: "evt_partial",
        event_type: "PushEvent",
        actor_api_url: actor_url,
        repo_api_url: stale_repo_url,
        status: "persisted",
        raw_payload: { "id" => "evt_partial" }
      )
      untouched = GithubPushEvent.create!(
        github_event_id: "evt_untouched",
        event_type: "PushEvent",
        actor_api_url: other_actor_url,
        repo_api_url: fresh_repo_url,
        status: "persisted",
        raw_payload: { "id" => "evt_untouched" }
      )
      rejected = GithubPushEvent.create!(
        github_event_id: "evt_rejected",
        event_type: "PushEvent",
        actor_api_url: actor_url,
        repo_api_url: fresh_repo_url,
        status: "rejected",
        rejection_reason: "missing_head",
        raw_payload: { "id" => "evt_rejected" }
      )

      RefreshPushEventStatuses.new(actor_api_url: actor_url).call

      assert_equal "enriched", enriched.reload.status
      assert enriched.enriched_at.present?
      assert_equal "partial_enrichment", partial.reload.status
      assert_nil partial.enriched_at
      assert_equal "persisted", untouched.reload.status
      assert_equal "rejected", rejected.reload.status
    end

    test "treats cached rows with nil refresh_after as stale to match the model semantics" do
      actor_url = "https://api.github.com/users/octocat"
      repo_url = "https://api.github.com/repos/octo-org/hello-world"

      GithubActor.create!(
        api_url: actor_url,
        login: "octocat",
        refresh_after: nil,
        raw_payload: { "url" => actor_url }
      )
      GithubRepository.create!(
        api_url: repo_url,
        full_name: "octo-org/hello-world",
        refresh_after: nil,
        raw_payload: { "url" => repo_url }
      )

      event = GithubPushEvent.create!(
        github_event_id: "evt_nil_refresh_after",
        event_type: "PushEvent",
        actor_api_url: actor_url,
        repo_api_url: repo_url,
        status: "persisted",
        raw_payload: { "id" => "evt_nil_refresh_after" }
      )

      RefreshPushEventStatuses.new(actor_api_url: actor_url, repo_api_url: repo_url).call

      assert_equal "enrichment_pending", event.reload.status
      assert_nil event.enriched_at
    end

    test "refreshes matching repository rows in a set-based update" do
      actor_url = "https://api.github.com/users/octocat"
      stale_actor_url = "https://api.github.com/users/stale"
      repo_url = "https://api.github.com/repos/octo-org/hello-world"
      other_repo_url = "https://api.github.com/repos/octo-org/other"

      GithubActor.create!(
        api_url: actor_url,
        login: "octocat",
        refresh_after: 2.hours.from_now,
        raw_payload: { "url" => actor_url }
      )
      GithubRepository.create!(
        api_url: repo_url,
        full_name: "octo-org/hello-world",
        refresh_after: 2.hours.from_now,
        raw_payload: { "url" => repo_url }
      )

      partial = GithubPushEvent.create!(
        github_event_id: "evt_repo_partial",
        event_type: "PushEvent",
        actor_api_url: stale_actor_url,
        repo_api_url: repo_url,
        status: "persisted",
        raw_payload: { "id" => "evt_repo_partial" }
      )
      enriched = GithubPushEvent.create!(
        github_event_id: "evt_repo_enriched",
        event_type: "PushEvent",
        actor_api_url: actor_url,
        repo_api_url: repo_url,
        status: "persisted",
        raw_payload: { "id" => "evt_repo_enriched" }
      )
      untouched = GithubPushEvent.create!(
        github_event_id: "evt_repo_untouched",
        event_type: "PushEvent",
        actor_api_url: actor_url,
        repo_api_url: other_repo_url,
        status: "persisted",
        raw_payload: { "id" => "evt_repo_untouched" }
      )

      RefreshPushEventStatuses.new(repo_api_url: repo_url).call

      assert_equal "partial_enrichment", partial.reload.status
      assert_equal "enriched", enriched.reload.status
      assert enriched.enriched_at.present?
      assert_equal "persisted", untouched.reload.status
    end
  end
end
