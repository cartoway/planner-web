# frozen_string_literal: true

require 'test_helper'

class OperationsHelperTest < ActionView::TestCase
  include OperationContactsHelper

  test 'contact_rows_filled_count uses email or phone depending on channel' do
    rows = [
      { email: 'a@example.com', phone: '' },
      { email: '', phone: '0600000000' },
      { email: 'b@example.com', phone: '0611111111' }
    ]

    assert_equal 2, contact_rows_filled_count(rows, :email)
    assert_equal 2, contact_rows_filled_count(rows, :sms)
    assert_equal 0, contact_rows_filled_count(rows, :none)
  end

  test 'contact_rows_count_badge_class is green yellow or red by fill ratio' do
    assert_equal 'text-bg-success', contact_rows_count_badge_class(4, 4)
    assert_equal 'text-bg-warning', contact_rows_count_badge_class(4, 5)
    assert_equal 'text-bg-danger', contact_rows_count_badge_class(3, 4)
    assert_equal 'text-bg-danger', contact_rows_count_badge_class(0, 5)
  end

  test 'driver contact rows mark already_sent from last_sent_at' do
    sent = OperationRoute.new(id: 1, ref: 'A', last_sent_at: Time.current, vehicle_snapshot: { 'contact_email' => 'a@b.c' })
    sent.define_singleton_method(:vehicle_name) { 'Truck' }
    sent.define_singleton_method(:driver_email) { 'a@b.c' }
    sent.define_singleton_method(:driver_phone) { nil }

    fresh = OperationRoute.new(id: 2, ref: 'B', last_sent_at: nil, vehicle_snapshot: {})
    fresh.define_singleton_method(:vehicle_name) { 'Van' }
    fresh.define_singleton_method(:driver_email) { nil }
    fresh.define_singleton_method(:driver_phone) { '0600000000' }

    rows = operation_driver_contact_rows([sent, fresh])
    assert rows.first[:already_sent]
    assert_not rows.last[:already_sent]
  end

  test 'destination contact groups mark already_sent from stop last_sent_at' do
    tracking = OperationDeliveryTracking.new(id: 11, destination_id: 22)
    stop = OperationStop.new(id: 33, last_sent_at: Time.current, destination_snapshot: { 'email' => 'd@e.f' })
    dest = Struct.new(:name, :street, :email, :phone_number).new('Dest', '1 rue', 'd@e.f', nil)
    tracking.define_singleton_method(:visit_stops) { [stop] }
    tracking.define_singleton_method(:destination) { dest }
    OperationDeliveryTracking.stubs(:preload_visit_stops!)

    rows = operation_destination_contact_groups([tracking]).flat_map { |group| group[:rows] }
    assert_equal 1, rows.size
    assert rows.first[:already_sent]
  end

  test 'delivery note contact groups mark already_sent from delivery_note_sent events' do
    planning = plannings(:planning_one)
    operation = publish_operation!(planning: planning, date: Date.current)
    stops = operation.operation_stops.where(kind: 'visit').order(:index).limit(2).to_a
    stop = stops.first
    other = stops.second || stop
    older = 2.hours.ago
    sent_at = 1.hour.ago
    OperationStopStatusEvent.create!(
      operation_stop: stop,
      status: OperationStopStatusEvent::DELIVERY_NOTE_SENT,
      recorded_at: older,
      source: 'backoffice',
      payload: { 'channel' => 'email', 'to' => 'old@example.com' }
    )
    OperationStopStatusEvent.create!(
      operation_stop: stop,
      status: OperationStopStatusEvent::DELIVERY_NOTE_SENT,
      recorded_at: sent_at,
      source: 'backoffice',
      payload: { 'channel' => 'email', 'to' => 'bl@example.com' }
    )

    rows = operation_delivery_note_contact_groups([stop, other].uniq).flat_map { |group| group[:rows] }
    by_id = rows.index_by { |row| row[:id] }
    assert by_id[stop.id][:already_sent]
    assert_includes by_id[stop.id][:sublabel].to_s, I18n.l(sent_at, format: :short)
    refute_includes by_id[stop.id][:sublabel].to_s, I18n.l(older, format: :short) if I18n.l(older, format: :short) != I18n.l(sent_at, format: :short)
    if other.id != stop.id
      assert_not by_id[other.id][:already_sent]
      refute_match(/Dernier envoi|Last sent/, by_id[other.id][:sublabel].to_s)
    end
  ensure
    Operation.where(customer_id: planning.customer_id).delete_all if planning
  end

  test 'delivery_note_send_flash_status maps notice and alert' do
    flash[:notice] = 'ok'
    flash[:alert] = nil
    assert_equal 'success', delivery_note_send_flash_status

    flash[:notice] = nil
    flash[:alert] = 'ko'
    assert_equal 'error', delivery_note_send_flash_status

    appearance = delivery_note_send_button_appearance('success', default_css: 'btn btn-outline-primary')
    assert_equal 'btn btn-success', appearance[:css]
    assert_equal 'fa-check', appearance[:icon]
  end

  test 'operation_stop_asides delegates to OperationStops::Asides' do
    stop = Struct.new(:delay_minutes, :time_window_delay_minutes, :phase, :kind, :status_label) do
      def treated? = true
    end.new(140, 20, 'delivered', 'visit', 'Livré')

    asides = operation_stop_asides(stop)
    assert_equal OperationStops::Asides.call(stop).map { |a| a[:kind] }, asides.map { |a| a[:kind] }
    assert_equal asides.first[:label], operation_stop_aside_text(stop, asides.first)
    assert_equal 'badge text-bg-warning', operation_stop_fiche_badge_class(stop, asides.first)
  end

  test 'operation_live_i18n merges board keys onto Asides kind templates' do
    live = operation_live_i18n
    assert live['stops'].present?
    assert live['stop_status'].is_a?(Hash)
    OperationStops::Asides::I18N_KEYS.each_key do |kind|
      assert_equal OperationStops::Asides.live_i18n[kind], live[kind]
    end
  end
end
