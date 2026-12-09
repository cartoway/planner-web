# frozen_string_literal: true

require 'test_helper'

class OperationDeliveryNotesFlashTest < ActiveSupport::TestCase
  class Host
    include AbstractController::Translation
    include OperationDeliveryNotesFlash

    public :delivery_notes_flash
  end

  setup do
    @host = Host.new
  end

  test 'keeps send_fail and appends invalid emails' do
    result = Operations::SendDeliveryNoteEmail::Result.new(queued: false, sent: 0, failed: 0)
    messages = @host.delivery_notes_flash(result, invalid_count: 2)
    assert_includes messages[:alert], I18n.t('operations.show.delivery_notes_send_fail')
    assert_includes messages[:alert], I18n.t('operations.show.delivery_notes_invalid_emails', count: 2)
  end

  test 'partial failure keeps notice and alert' do
    result = Operations::SendDeliveryNoteEmail::Result.new(queued: false, sent: 2, failed: 1)
    messages = @host.delivery_notes_flash(result, invalid_count: 0)
    assert_equal I18n.t('operations.show.delivery_notes_send_success', count: 2), messages[:notice]
    assert_equal I18n.t('operations.show.delivery_notes_send_partial_fail', count: 1), messages[:alert]
  end
end
