# frozen_string_literal: true

require 'test_helper'

class OperationsContactsListRowsPartialTest < ActionView::TestCase
  test 'email-only channels hide the phone field' do
    render partial: 'operations/contacts_list_rows', locals: {
      rows: [{ id: 1, label: 'Stop', email: 'a@b.com' }],
      channels: [:email],
      param_namespace: 'stops',
      allow_reorder: false,
      show_channels: true,
      email_key: 'email',
      phone_key: 'phone_number'
    }

    assert_select 'i.fa-envelope', 1
    assert_select 'i.fa-phone', 0
  end

  test 'sms channel shows the phone field' do
    render partial: 'operations/contacts_list_rows', locals: {
      rows: [{ id: 1, label: 'Stop', phone: '0600000000' }],
      channels: [:sms],
      param_namespace: 'stops',
      allow_reorder: false,
      show_channels: true,
      email_key: 'email',
      phone_key: 'phone_number'
    }

    assert_select 'i.fa-phone', 1
    assert_select 'i.fa-envelope', 0
  end
end
