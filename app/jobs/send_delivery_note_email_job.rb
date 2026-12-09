# frozen_string_literal: true

# Background send of delivery-note PDFs. Not in Job::ASYNC_KINDS — no UI progress.
# locale is captured at enqueue (request/user); worker default_locale must not win.
SendDeliveryNoteEmailJobStruct = Job.new(:operation_id, :stop_ids, :locale) unless defined?(SendDeliveryNoteEmailJobStruct)
class SendDeliveryNoteEmailJob < SendDeliveryNoteEmailJobStruct
  def perform
    operation = Operation.find_by(id: operation_id)
    return unless operation

    stops = operation.operation_stops.where(id: stop_ids).includes(:operation_route, :destination).to_a
    Operations::SendDeliveryNoteEmail.call(operation: operation, stops: stops, locale: locale)
  end
end
