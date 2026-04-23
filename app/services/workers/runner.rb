module Workers
  class Runner
    def initialize(
      poll_interval: ENV.fetch("WORKER_POLL_INTERVAL_SECONDS", 2).to_i,
      processor: ProcessNextJob.new,
      raise_on_errors: false,
      signal_names: %w[TERM INT]
    )
      @poll_interval = poll_interval
      @processor = processor
      @raise_on_errors = raise_on_errors
      @signal_names = signal_names
      @shutdown_requested = false
      @previous_signal_handlers = {}
    end

    def call
      install_signal_handlers
      Observability::EventLogger.info("worker.started", poll_interval_seconds: poll_interval)

      until shutdown_requested?
        begin
          processed = processor.call
          sleep_between_polls unless processed || shutdown_requested?
        rescue StandardError => error
          Observability::EventLogger.error("worker.loop_failed", error: error.class.name, message: error.message)
          raise if raise_on_errors

          sleep_between_polls unless shutdown_requested?
        end
      end

      Observability::EventLogger.info("worker.stopped")
    ensure
      restore_signal_handlers
    end

    def request_shutdown(signal_name)
      return if shutdown_requested?

      @shutdown_requested = true
      Observability::EventLogger.warn("worker.shutdown_requested", signal: signal_name)
    end

    private

    attr_reader :processor
    attr_reader :poll_interval
    attr_reader :raise_on_errors
    attr_reader :signal_names
    attr_reader :previous_signal_handlers

    def shutdown_requested?
      @shutdown_requested
    end

    def install_signal_handlers
      signal_names.each do |signal_name|
        previous_signal_handlers[signal_name] = Signal.trap(signal_name) { request_shutdown(signal_name) }
      end
    end

    def restore_signal_handlers
      previous_signal_handlers.each do |signal_name, handler|
        Signal.trap(signal_name, handler)
      end
    end

    def sleep_between_polls
      deadline = Time.current + poll_interval

      while !shutdown_requested? && Time.current < deadline
        sleep([ deadline - Time.current, 1 ].min)
      end
    end
  end
end
