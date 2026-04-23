require "test_helper"

module Workers
  class RunnerTest < ActiveSupport::TestCase
    class SequencedProcessor
      attr_reader :call_count

      def initialize(outcomes)
        @outcomes = outcomes
        @call_count = 0
      end

      def call
        @call_count += 1
        outcome = @outcomes.fetch(@call_count - 1)
        raise outcome if outcome.is_a?(Exception)

        outcome
      end
    end

    test "continues after standard errors in the worker loop" do
      processor = SequencedProcessor.new([ StandardError.new("temporary failure"), Interrupt.new ])

      assert_raises(Interrupt) do
        Runner.new(poll_interval: 0, processor:, raise_on_errors: false).call
      end

      assert_equal 2, processor.call_count
    end
  end
end
