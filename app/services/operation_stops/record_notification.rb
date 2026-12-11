# frozen_string_literal: true

module OperationStops
  # Timeline event for backoffice notifications (email / SMS / delivery note).
  # Does not move the status cursor; optional mark_sent! updates last_sent_* for transmit modals.
  class RecordNotification
    def self.call(operation_stop:, status:, channel:, to:, mark_sent: false)
      return unless operation_stop

      RecordStatus.call(
        operation_stop: operation_stop,
        status: status,
        recorded_at: Time.current,
        source: 'backoffice',
        update_cursor: false,
        payload: { 'channel' => channel, 'to' => to }
      )
      operation_stop.mark_sent!(channel) if mark_sent
    end
  end
end
