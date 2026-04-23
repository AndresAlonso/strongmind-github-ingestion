ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"
require "webmock/minitest"

module ActiveSupport
  class TestCase
    parallelize(workers: 1)

    WebMock.disable_net_connect!(allow_localhost: true)

    setup do
      [
        PipelineJob,
        GithubPushEvent,
        GithubRepository,
        GithubActor,
        GithubEventRejection,
        ObjectBlob,
        GithubFeedCursor
      ].each(&:delete_all)
    end
  end
end
