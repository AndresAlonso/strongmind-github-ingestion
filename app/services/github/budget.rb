module Github
  class Budget
    DEFAULT_FEED_RESERVE = ENV.fetch("GITHUB_FEED_REQUEST_RESERVE", 10).to_i

    def initialize(cursor:, feed_reserve: DEFAULT_FEED_RESERVE)
      @cursor = cursor
      @feed_reserve = feed_reserve
    end

    def allow_poll?
      return true unless constrained?

      cursor.rate_limit_remaining.to_i.positive?
    end

    def allow_enrichment?
      return true unless constrained?

      cursor.rate_limit_remaining.to_i > feed_reserve
    end

    def reserve_enrichment_request!
      return true unless constrained?

      cursor.with_lock do
        cursor.reload

        if !constrained?
          true
        elsif cursor.rate_limit_remaining.to_i > feed_reserve
          cursor.update!(rate_limit_remaining: cursor.rate_limit_remaining.to_i - 1)
          true
        else
          false
        end
      end
    end

    def retry_at
      cursor.rate_limit_reset_at || 5.minutes.from_now
    end

    private

    attr_reader :cursor, :feed_reserve

    def constrained?
      cursor.rate_limit_remaining.present? &&
        cursor.rate_limit_reset_at.present? &&
        Time.current < cursor.rate_limit_reset_at
    end
  end
end
