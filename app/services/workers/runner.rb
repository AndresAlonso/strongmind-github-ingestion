module Workers
  class Runner
    def initialize(
      poll_interval: ENV.fetch("WORKER_POLL_INTERVAL_SECONDS", 2).to_i,
      processor: ProcessNextJob.new,
      raise_on_errors: false
    )
      @poll_interval = poll_interval
      @processor = processor
      @raise_on_errors = raise_on_errors
    end

    def call
      Observability::EventLogger.info("worker.started", poll_interval_seconds: poll_interval)

      loop do
        processed = processor.call
        sleep(poll_interval) unless processed
      rescue StandardError => error
        Observability::EventLogger.error("worker.loop_failed", error: error.class.name, message: error.message)
        raise if raise_on_errors

        sleep(poll_interval)
      end
    end

    private

    attr_reader :processor
    attr_reader :poll_interval
    attr_reader :raise_on_errors
  end
end
