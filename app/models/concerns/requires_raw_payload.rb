module RequiresRawPayload
  extend ActiveSupport::Concern

  included do
    validate :raw_payload_must_be_present
  end

  private

  # jsonb columns default to {}, so we only reject nil here.
  def raw_payload_must_be_present
    errors.add(:raw_payload, "can't be blank") if raw_payload.nil?
  end
end
