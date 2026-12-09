# frozen_string_literal: true

module OperationDeliveryNotesFlash
  extend ActiveSupport::Concern

  private

  def delivery_notes_flash(result, invalid_count: 0)
    messages = {}
    if result.queued?
      messages[:notice] = t('operations.show.delivery_notes_queued', count: result.sent)
    elsif result.sent.positive? && result.failed.to_i.positive?
      messages[:notice] = t('operations.show.delivery_notes_send_success', count: result.sent)
      messages[:alert] = t('operations.show.delivery_notes_send_partial_fail', count: result.failed)
    elsif result.sent.positive?
      messages[:notice] = t('operations.show.delivery_notes_send_success', count: result.sent)
    else
      messages[:alert] = t('operations.show.delivery_notes_send_fail')
    end

    return messages if invalid_count.to_i.zero?

    invalid_msg = t('operations.show.delivery_notes_invalid_emails', count: invalid_count)
    messages[:alert] = [messages[:alert], invalid_msg].compact.join(' ')
    messages
  end
end
