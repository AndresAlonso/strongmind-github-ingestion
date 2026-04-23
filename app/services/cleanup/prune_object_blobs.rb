module Cleanup
  class PruneObjectBlobs
    DEFAULT_RETENTION_DAYS = 30

    def self.retention_days
      configured_days = Integer(ENV.fetch("OBJECT_BLOB_RETENTION_DAYS", DEFAULT_RETENTION_DAYS))
      configured_days >= 0 ? configured_days : DEFAULT_RETENTION_DAYS
    rescue ArgumentError, TypeError
      DEFAULT_RETENTION_DAYS
    end

    def self.retention_period
      retention_days.days
    end

    def initialize(object_store: Storage::ObjectStore.new, retention_period: self.class.retention_period)
      @object_store = object_store
      @retention_period = retention_period
    end

    def call
      return unless object_store.enabled?

      ObjectBlob.where(referenced: false)
                .where("updated_at < ?", retention_period.ago)
                .find_each do |blob|
        object_store.delete_blob!(blob)
      end
    end

    private

    attr_reader :object_store, :retention_period
  end
end
