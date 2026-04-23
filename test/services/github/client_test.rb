require "test_helper"

module Github
  class ClientTest < ActiveSupport::TestCase
    test "fixture mode returns the deterministic public events payload" do
      response = Client.new(source_mode: "fixture").fetch_events

      assert_equal 200, response.status
      assert_equal "evt_push_001", response.body.first.fetch("id")
      assert_equal Client::EVENTS_URL, response.url
    end

    test "escapes bracketed bot actor urls before requesting them" do
      stub = stub_request(:get, "https://api.github.com/users/github-actions%5Bbot%5D")
             .to_return(
               status: 200,
               body: { id: 1, login: "github-actions[bot]", url: "https://api.github.com/users/github-actions[bot]" }.to_json,
               headers: { "Content-Type" => "application/json" }
             )

      response = Client.new(source_mode: "live").fetch_json(url: "https://api.github.com/users/github-actions[bot]")

      assert_requested stub
      assert_equal 200, response.status
      assert_equal "github-actions[bot]", response.body.fetch("login")
    end

    test "raises after exhausting retries on server errors" do
      stub_request(:get, Client::EVENTS_URL)
        .to_return(status: 500, body: { message: "boom" }.to_json, headers: { "Content-Type" => "application/json" })

      error = assert_raises(RequestFailed) do
        Client.new(source_mode: "live", max_retries: 0).fetch_events
      end

      assert_match "failed with status 500", error.message
    end

    test "returns rate limited responses without raising" do
      stub_request(:get, Client::EVENTS_URL)
        .to_return(status: 429, body: { message: "rate limited" }.to_json, headers: { "Content-Type" => "application/json" })

      response = Client.new(source_mode: "live", max_retries: 0).fetch_events

      assert_equal 429, response.status
      assert response.rate_limited?
    end

    test "rejects non-github hosts before making a request" do
      error = assert_raises(NonRetryableResponse) do
        Client.new(source_mode: "live").fetch_json(url: "https://example.com/users/octocat")
      end

      assert_match "Disallowed GitHub URL", error.message
    end
  end
end
