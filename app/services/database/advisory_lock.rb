require "zlib"

module Database
  class AdvisoryLock
    def self.with_lock(name)
      acquired = false
      key = Zlib.crc32(name.to_s)
      connection = ActiveRecord::Base.connection
      quoted_key = connection.quote(key)
      acquired = ActiveModel::Type::Boolean.new.cast(
        connection.select_value("SELECT pg_try_advisory_lock(#{quoted_key})")
      )

      yield acquired
    ensure
      connection&.execute("SELECT pg_advisory_unlock(#{quoted_key})") if acquired
    end
  end
end
