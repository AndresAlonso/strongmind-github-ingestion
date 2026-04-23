require "test_helper"

module Database
  class AdvisoryLockTest < ActiveSupport::TestCase
    test "yields true when the lock is available" do
      acquired = nil
      AdvisoryLock.with_lock("advisory-lock-test") do |lock_acquired|
        acquired = lock_acquired
      end

      assert_equal true, acquired
    end

    test "releases the lock when the block raises" do
      lock_name = "advisory-lock-raise-test"

      assert_raises RuntimeError do
        AdvisoryLock.with_lock(lock_name) do |acquired|
          assert_equal true, acquired
          raise "boom"
        end
      end

      reacquired = nil
      AdvisoryLock.with_lock(lock_name) do |acquired|
        reacquired = acquired
      end

      assert_equal true, reacquired
    end
  end
end
