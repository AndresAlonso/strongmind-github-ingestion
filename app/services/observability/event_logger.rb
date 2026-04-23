require "json"

module Observability
  class EventLogger
    def self.info(event, payload = {})
      log(:info, event, payload)
    end

    def self.warn(event, payload = {})
      log(:warn, event, payload)
    end

    def self.error(event, payload = {})
      log(:error, event, payload)
    end

    def self.log(level, event, payload = {})
      Rails.logger.public_send(
        level,
        {
          event:,
          timestamp: Time.current.iso8601,
          **payload.compact
        }.to_json
      )
    end
  end
end
