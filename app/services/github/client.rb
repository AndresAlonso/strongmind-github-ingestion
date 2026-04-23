require "json"
require "net/http"

module Github
  class Client
    EVENTS_URL = "https://api.github.com/events".freeze
    DEFAULT_ALLOWED_HOSTS = %w[api.github.com avatars.githubusercontent.com].freeze
    DEFAULT_HEADERS = {
      "Accept" => "application/vnd.github+json",
      "X-GitHub-Api-Version" => "2022-11-28"
    }.freeze

    def initialize(
      source_mode: ENV.fetch("GITHUB_SOURCE_MODE", "live"),
      fixture_root: ENV.fetch("GITHUB_FIXTURE_ROOT", Rails.root.join("test/fixtures/github").to_s),
      user_agent: ENV.fetch("GITHUB_USER_AGENT", "strongmind-github-ingestion"),
      max_retries: ENV.fetch("GITHUB_HTTP_MAX_RETRIES", 2).to_i,
      events_url: EVENTS_URL,
      allowed_hosts: DEFAULT_ALLOWED_HOSTS
    )
      @source_mode = source_mode
      @fixture_root = Pathname.new(fixture_root)
      @user_agent = user_agent
      @max_retries = max_retries
      @events_url = events_url
      @allowed_hosts = Array(allowed_hosts).map { |host| host.to_s.downcase }.freeze
      @fixture_manifest = nil
    end

    def fetch_events(etag: nil)
      fixture_mode? ? fixture_events_response : perform_request(events_url, etag:)
    end

    def fetch_json(url:, etag: nil)
      fixture_mode? ? fixture_response(url:, binary: false) : perform_request(url, etag:)
    end

    def fetch_binary(url:, etag: nil)
      fixture_mode? ? fixture_response(url:, binary: true) : perform_request(url, etag:, parse_json: false)
    end

    private

    NETWORK_ERRORS = [
      Net::OpenTimeout,
      Net::ReadTimeout,
      EOFError,
      SocketError,
      OpenSSL::SSL::SSLError
    ].freeze

    attr_reader :source_mode, :fixture_root, :user_agent, :max_retries, :events_url, :allowed_hosts

    def fixture_mode?
      source_mode == "fixture"
    end

    def fixture_events_response
      Response.new(
        status: 200,
        headers: {
          "etag" => "\"fixture-events\"",
          "x-poll-interval" => "60",
          "x-ratelimit-remaining" => "60",
          "x-ratelimit-reset" => (1.hour.from_now.to_i).to_s
        },
        body: JSON.parse(File.read(fixture_root.join("events.json"))),
        url: events_url
      )
    end

    def fixture_response(url:, binary:)
      entry = fixture_manifest.fetch(url) do
        raise NonRetryableResponse, "No fixture registered for #{url}"
      end

      file_path = fixture_root.join(entry.fetch("file"))
      body =
        if binary
          File.binread(file_path)
        else
          JSON.parse(File.read(file_path))
        end

      Response.new(
        status: entry.fetch("status", 200),
        headers: entry.fetch("headers", {}),
        body:,
        url:
      )
    end

    def fixture_manifest
      @fixture_manifest ||= JSON.parse(File.read(fixture_root.join("resources.json")))
    end

    def perform_request(url, etag:, parse_json: true)
      attempts = 0
      loop do
        attempts += 1
        parsed_response = request_once(url, etag:, parse_json:)
        return parsed_response unless parsed_response.server_error?

        retry_server_error!(url:, attempt: attempts, status: parsed_response.status)
      rescue JSON::ParserError => error
        raise NonRetryableResponse, "Unexpected JSON response from #{url}: #{error.message}"
      rescue URI::InvalidURIError => error
        raise NonRetryableResponse, "Invalid GitHub URL #{url}: #{error.message}"
      rescue *NETWORK_ERRORS => error
        retry_network_error!(url:, attempt: attempts, error:)
      end
    end

    def request_once(url, etag:, parse_json:)
      response = perform_http_get(build_uri(url), etag:)
      parsed_response = build_response(response, url:, parse_json:)
      validate_response!(parsed_response, url:)
      parsed_response
    end

    def parse_response_body(response, parse_json:)
      return nil if response.code.to_i == 304
      return response.body unless parse_json
      return nil if response.body.blank?

      JSON.parse(response.body)
    end

    def perform_http_get(uri, etag:)
      Net::HTTP.start(
        uri.host,
        uri.port,
        use_ssl: uri.scheme == "https",
        read_timeout: 10,
        open_timeout: 5
      ) do |http|
        http.get(uri.request_uri, request_headers(etag:))
      end
    end

    def request_headers(etag:)
      DEFAULT_HEADERS.merge("User-Agent" => user_agent).tap do |headers|
        headers["If-None-Match"] = etag if etag.present?
      end
    end

    def build_response(response, url:, parse_json:)
      Response.new(
        status: response.code.to_i,
        headers: response.to_hash.transform_values { |value| Array(value).join(",") },
        body: parse_response_body(response, parse_json:),
        url:
      )
    end

    def log_retry(url:, attempt:, status: nil, error: nil)
      Observability::EventLogger.warn(
        "github.request.retry",
        url:,
        status:,
        error:,
        attempt:
      )
    end

    def build_uri(url)
      uri = URI.parse(normalize_url(url))
      validate_allowed_uri!(uri)
      uri
    end

    def normalize_url(url)
      url.gsub("[", "%5B").gsub("]", "%5D")
    end

    def validate_allowed_uri!(uri)
      unless uri.scheme.to_s.downcase == "https" && allowed_hosts.include?(uri.host.to_s.downcase)
        raise NonRetryableResponse, "Disallowed GitHub URL #{uri}"
      end
    end

    def validate_response!(response, url:)
      return if response.successful? || response.not_modified? || response.rate_limited? || response.server_error?

      raise NonRetryableResponse, "GitHub request to #{url} failed with status #{response.status}"
    end

    def retry_server_error!(url:, attempt:, status:)
      if attempt <= max_retries
        log_retry(url:, attempt:, status:)
        sleep attempt
        return
      end

      raise RequestFailed, "GitHub request to #{url} failed with status #{status}"
    end

    def retry_network_error!(url:, attempt:, error:)
      if attempt <= max_retries
        log_retry(url:, attempt:, error: error.class.name)
        sleep attempt
        return
      end

      raise RequestFailed, "#{error.class}: #{error.message}"
    end
  end
end
