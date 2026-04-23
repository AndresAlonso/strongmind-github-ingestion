require "test_helper"

module Github
  class BudgetTest < ActiveSupport::TestCase
    self.use_transactional_tests = false

    Cursor = Struct.new(:rate_limit_remaining, :rate_limit_reset_at, keyword_init: true)

    test "allows polling and enrichment when the cursor is unconstrained" do
      budget = Budget.new(cursor: Cursor.new(rate_limit_remaining: nil, rate_limit_reset_at: nil))

      assert budget.allow_poll?
      assert budget.allow_enrichment?
      assert_operator budget.retry_at, :>, 4.minutes.from_now
    end

    test "reserves a slice of remaining requests for the poller" do
      cursor = Cursor.new(rate_limit_remaining: 10, rate_limit_reset_at: 30.minutes.from_now)
      budget = Budget.new(cursor:, feed_reserve: 5)

      assert budget.allow_poll?
      assert budget.allow_enrichment?

      budget = Budget.new(cursor:, feed_reserve: 10)

      assert budget.allow_poll?
      assert_not budget.allow_enrichment?
    end

    test "blocks polling when the current rate limit window is exhausted" do
      budget = Budget.new(
        cursor: Cursor.new(rate_limit_remaining: 0, rate_limit_reset_at: 15.minutes.from_now)
      )

      assert_not budget.allow_poll?
      assert_not budget.allow_enrichment?
    end

    test "uses the current rate limit reset time when available" do
      reset_at = 12.minutes.from_now
      budget = Budget.new(cursor: Cursor.new(rate_limit_remaining: 0, rate_limit_reset_at: reset_at))

      assert_in_delta reset_at.to_i, budget.retry_at.to_i, 1
    end

    test "atomically reserves enrichment budget across concurrent workers" do
      cursor = GithubFeedCursor.create!(
        name: "budget_concurrency_test",
        rate_limit_remaining: 11,
        rate_limit_reset_at: 30.minutes.from_now
      )
      start_signal = Queue.new
      ready_signal = Queue.new
      results = Queue.new

      threads = 2.times.map do
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            ready_signal << true
            start_signal.pop

            fresh_cursor = GithubFeedCursor.find(cursor.id)
            results << Budget.new(cursor: fresh_cursor, feed_reserve: 10).reserve_enrichment_request!
          end
        end
      end

      2.times { ready_signal.pop }
      2.times { start_signal << true }
      threads.each(&:join)

      outcomes = 2.times.map { results.pop }

      assert_equal 1, outcomes.count(true)
      assert_equal 1, outcomes.count(false)
      assert_equal 10, cursor.reload.rate_limit_remaining
    ensure
      threads&.each(&:kill)
    end
  end
end
