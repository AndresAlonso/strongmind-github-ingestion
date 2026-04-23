module Github
  class Response
    attr_reader :status, :headers, :body, :url

    def initialize(status:, headers:, body:, url:)
      @status = status.to_i
      @headers = headers.transform_keys { |key| key.to_s.downcase }
      @body = body
      @url = url
    end

    def successful?
      (200..299).cover?(status)
    end

    def not_modified?
      status == 304
    end

    def rate_limited?
      [ 403, 429 ].include?(status)
    end

    def server_error?
      (500..599).cover?(status)
    end

    def etag
      headers["etag"]
    end

    def poll_interval
      headers["x-poll-interval"]&.to_i
    end

    def rate_limit_remaining
      value = headers["x-ratelimit-remaining"]
      value.nil? ? nil : value.to_i
    end

    def rate_limit_reset_at
      value = headers["x-ratelimit-reset"]
      value.present? ? Time.zone.at(value.to_i) : nil
    end

    def retry_after_at
      value = headers["retry-after"]
      value.present? ? value.to_i.seconds.from_now : nil
    end

    def next_poll_after
      if rate_limited?
        retry_after_at || rate_limit_reset_at || 5.minutes.from_now
      elsif poll_interval.present? && poll_interval.positive?
        poll_interval.seconds.from_now
      end
    end
  end
end
