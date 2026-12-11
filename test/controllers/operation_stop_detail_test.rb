# frozen_string_literal: true

require 'test_helper'

class OperationStopDetailTest < ActionController::TestCase
  tests OperationStopsController

  setup do
    @reseller = resellers(:reseller_one)
    request.host = @reseller.host
    sign_in users(:user_one)
    @planning = plannings(:planning_one)
    @operation = publish_operation!(planning: @planning)
    @stop = @operation.operation_stops.where(kind: 'visit').order(:index).first
    OperationStops::RecordStatus.call(operation_stop: @stop, status: 'delivered', recorded_at: Time.zone.parse('2026-09-25 11:00'), source: 'mobile')
  end

  teardown do
    Operation.where(customer_id: @planning.customer_id).delete_all
  end

  test 'fiche shows destination email from the snapshot' do
    email = 'client@example.com'
    @stop.update_columns(
      destination_snapshot: (@stop.destination_snapshot || {}).merge('email' => email, 'phone_number' => '0600000000')
    )

    get :show, params: { id: @stop.id }

    assert_response :success
    assert_includes response.body, email
    assert_includes response.body, "mailto:#{email}"
    assert_includes response.body, 'fa-envelope'
  end

  test 'timeline shows a map pin when the status event has a GPS position' do
    event = @stop.operation_stop_status_events.order(:id).last
    event.update_columns(payload: { 'lat' => 48.8566, 'lng' => 2.3522 })

    get :show, params: { id: @stop.id }

    assert_response :success
    assert_includes response.body, 'operation-timeline-position'
    assert_includes response.body, 'fa-location-dot'
    assert_match(/data-lat=['"]48\.8566['"]/, response.body)
    assert_match(/data-lng=['"]2\.3522['"]/, response.body)
    assert_includes response.body, 'v2--operation-show#centerStatusPosition'
  end

  test 'actual time and status history show the full date when off the operation day' do
    Time.use_zone('Hawaii') do
      # Update via the association the clock reads (setup may have cached another Operation instance).
      operation = @stop.operation_route.operation
      operation.allow_past_date = true
      operation.update!(date: Date.new(2026, 9, 30))
      @stop.update!(status_updated_at: Time.zone.local(2026, 9, 30, 9, 0))
      assert_equal '09:00', @stop.actual_clock

      @stop.update!(status_updated_at: Time.zone.local(2026, 9, 29, 22, 5))
      @stop.operation_stop_status_events.update_all(recorded_at: Time.zone.local(2026, 10, 1, 11, 0))
      assert_equal '29-09-2026 22:05', @stop.reload.actual_clock
    end

    get :show, params: { id: @stop.id }

    assert_response :success
    assert_includes response.body, '29-09-2026 22:05'
    assert_includes response.body, '01-10-2026 11:00'
    assert_includes response.body, I18n.t('operations.show.arrival')
    assert_includes response.body, I18n.t('operations.show.departure')
  end

  test 'delay is computed from planned and actual departure' do
    day = @operation.date
    @stop.update_columns(
      stop_snapshot: @stop.stop_snapshot.merge('time' => 9 * 3600),
      visit_snapshot: (@stop.visit_snapshot || {}).merge('duration' => 10 * 60),
      status_updated_at: Time.zone.local(day.year, day.month, day.day, 9, 25)
    )

    assert_equal 15, @stop.delay_minutes
    assert_equal '09:00', @stop.planned_arrival_clock
    assert_equal '09:10', @stop.planned_departure_clock
    assert_equal '09:15', @stop.actual_arrival_clock
    assert_equal '09:25', @stop.actual_departure_clock
  end

  test 'show labels arrival as planned/estimated and departure as planned/actual' do
    get :show, params: { id: @stop.id }
    assert_response :success
    assert_includes response.body, I18n.t('operations.show.time.arrival.planned')
    assert_includes response.body, I18n.t('operations.show.time.arrival.estimated')
    assert_includes response.body, I18n.t('operations.show.time.departure.planned')
    assert_includes response.body, I18n.t('operations.show.time.departure.actual')
    assert_select '.operation-time-block', minimum: 2
  end

  test 'show renders the stop detail and status history for the sidebar' do
    get :show, params: { id: @stop.id }
    assert_response :success
    assert_includes response.body, 'form_sidebar'
    assert_includes response.body, @stop.destination_snapshot['name']
    assert_includes response.body, 'operation-timeline'
    assert_includes response.body, 'is-delivered is-latest'
    @stop.update!(visit_snapshot: @stop.visit_snapshot.merge(
      'duration' => 600,
      'time_window_start_1' => 10 * 3600,
      'time_window_end_1' => 12 * 3600,
      'time_window_start_2' => 14 * 3600,
      'time_window_end_2' => 16 * 3600
    ))
    get :show, params: { id: @stop.id }
    assert_includes response.body, '00:10:00'
    assert_includes response.body, '10:00 – 12:00 et 14:00 – 16:00'
    assert_includes response.body, I18n.t('operations.show.time_windows')
    assert_includes response.body, I18n.t('plannings.edit.stop_status.delivered')
    assert_includes response.body, delivery_note_operation_stop_path(@stop)
  end

  test 'show renders status reset in the timeline' do
    OperationStops::RecordStatus.call(
      operation_stop: @stop,
      status: nil,
      recorded_at: Time.zone.parse('2026-09-25 12:00'),
      source: 'mobile'
    )

    get :show, params: { id: @stop.id }

    assert_response :success
    assert_includes response.body, 'is-none is-latest'
    assert_includes response.body, I18n.t('operations.show.status_reset')
  end

  test 'transferred stop hides late badge and actual clock in the sidebar' do
    target = @operation.operation_routes.planned.where.not(id: @stop.operation_route_id).detect { |route| route.route_id.present? }
    skip 'Need a second vehicle route in the operation' unless target

    OperationStops::Transfer.call(
      operation_stop: @stop,
      target_operation_route: target,
      recorded_at: Time.zone.parse('2026-09-25 18:00'),
      source: 'mobile'
    )

    get :show, params: { id: @stop.id }

    assert_response :success
    assert_nil @stop.reload.actual_clock
    assert_nil @stop.delay_minutes
    assert_select '.badge.text-bg-warning', count: 0
    assert_select '.operation-time-block .operation-split div:last-child strong', text: '—'
  end

  test 'rest sidebar keeps schedule and timeline without details' do
    rest = @operation.operation_stops.find_by!(kind: 'rest')
    OperationStops::RecordStatus.call(
      operation_stop: rest,
      status: 'started',
      recorded_at: Time.zone.parse('2026-09-25 12:00'),
      source: 'mobile'
    )

    get :show, params: { id: rest.id }

    assert_response :success
    assert_includes response.body, I18n.t('operations.show.planned')
    assert_includes response.body, I18n.t('operations.show.actual')
    assert_includes response.body, 'operation-timeline'
    assert_includes response.body, I18n.t('plannings.edit.stop_rest_status.started')
    assert_not_includes response.body, I18n.t('operations.show.details')
    assert_not_includes response.body, I18n.t('operations.show.address')
    assert_not_includes response.body, I18n.t('operations.show.proof')
  end

  test 'store timeline translates atstore via stop_store_status' do
    store = stores(:store_one)
    reload_stop = @operation.operation_routes.planned.first.operation_stops.create!(
      kind: 'store',
      index: 99,
      sync_state: 'active',
      active: true,
      store: store,
      store_snapshot: { 'name' => store.name, 'lat' => store.lat, 'lng' => store.lng }
    )
    OperationStops::RecordStatus.call(
      operation_stop: reload_stop,
      status: 'atstore',
      recorded_at: Time.zone.parse('2026-09-25 10:54'),
      source: 'demo'
    )
    OperationStops::RecordStatus.call(
      operation_stop: reload_stop,
      status: 'finished',
      recorded_at: Time.zone.parse('2026-09-25 10:56'),
      source: 'demo'
    )

    get :show, params: { id: reload_stop.id }

    assert_response :success
    assert_includes response.body, I18n.t('plannings.edit.stop_store_status.atstore')
    assert_includes response.body, I18n.t('plannings.edit.stop_store_status.finished')
    assert_not_includes response.body, '>atstore<'
  end

  test 'delivery note opens the printable note for a delivered visit' do
    get :delivery_note, params: { id: @stop.id }
    assert_response :success
    assert_includes response.body, I18n.t('stops.delivery_note.title')
    assert_includes response.body, @stop.destination_snapshot['name']
    assert_includes response.body, 'print-layout'
    assert_includes response.body, 'v2/application'
    assert_includes response.body, '.delivery-note-title-block'
  end

  test 'delivery note page shows send button and fiche does not' do
    @planning.customer.update_columns(enable_email_destination: true)
    @stop.update!(destination_snapshot: @stop.destination_snapshot.merge('email' => 'client@example.com'))

    get :show, params: { id: @stop.id }
    assert_response :success
    refute_includes response.body, send_delivery_note_operation_stop_path(@stop)

    get :delivery_note, params: { id: @stop.id }
    assert_response :success
    assert_includes response.body, send_delivery_note_operation_stop_path(@stop)
    assert_includes response.body, I18n.t('operations.show.send_delivery_note')
  end

  test 'send_delivery_note emails the pdf to the destination' do
    @planning.customer.update_columns(enable_email_destination: true)
    @stop.update!(destination_snapshot: @stop.destination_snapshot.merge('email' => 'client@example.com'))
    Operations::DeliveryNotePdf.stubs(:call).returns("%PDF-1.4\n%%EOF\n")

    assert_difference 'ActionMailer::Base.deliveries.size', 1 do
      post :send_delivery_note, params: { id: @stop.id }
    end
    assert_redirected_to delivery_note_operation_stop_path(@stop)
    notice = flash[:notice]
    assert notice.present?
    assert_nil flash[:alert]
    mail = ActionMailer::Base.deliveries.last
    assert_includes mail.to, 'client@example.com'
    assert mail.attachments.any? { |a| a.filename.end_with?('.pdf') }

    get :delivery_note, params: { id: @stop.id }
    assert_response :success
    assert_select '.delivery-note-actions button.btn-success[disabled] .fa-check'
    assert_select '.flash-message[data-level=notice]', text: notice
    assert_select '#v2-toast-stack[data-controller="v2--toast"]'
  end

  test 'send_delivery_note shows error button state when send fails' do
    @planning.customer.update_columns(enable_email_destination: true)
    @stop.update!(destination_snapshot: @stop.destination_snapshot.merge('email' => 'client@example.com'))
    Operations::SendDeliveryNoteEmail.stubs(:enqueue).returns(
      Operations::SendDeliveryNoteEmail::Result.new(queued: false, sent: 0, failed: 1)
    )

    post :send_delivery_note, params: { id: @stop.id }
    assert_redirected_to delivery_note_operation_stop_path(@stop)
    alert = flash[:alert]
    assert alert.present?

    get :delivery_note, params: { id: @stop.id }
    assert_response :success
    assert_select '.delivery-note-actions button.btn-danger[disabled] .fa-times'
    assert_select '.flash-message[data-level=alert]', text: alert
    assert_select '#v2-toast-stack[data-controller="v2--toast"]'
  end

  test 'send_delivery_note rejects non exportable stops' do
    @planning.customer.update_columns(enable_email_destination: true)
    @stop.update_columns(status: 'intransit')
    post :send_delivery_note, params: { id: @stop.id }
    assert_response :not_found
  end

  test 'send_delivery_note is denied when transmit is not usable' do
    @planning.customer.update_columns(enable_email_destination: true)
    @stop.update!(destination_snapshot: @stop.destination_snapshot.merge('email' => 'client@example.com'))
    spaces = Preferences::Catalog.default_spaces.deep_dup
    spaces['operations']['actions']['segment_controls']['transmit'] = { 'visible' => true, 'usable' => false }
    role = Role.create!(
      reseller: @reseller,
      name: "no-transmit-stop-#{SecureRandom.hex(4)}",
      planning_toolbar: Preferences::Catalog.default_planning_toolbar,
      spaces: Preferences::Catalog.normalize_spaces(spaces)
    )
    user = users(:user_one)
    user.update!(role_id: role.id)

    post :send_delivery_note, params: { id: @stop.id }
    assert_redirected_to root_url
  ensure
    user&.update!(role_id: nil)
    role&.destroy
  end

  test 'delivery note shows actual/planned quantity when they diverge' do
    stop = @operation.operation_stops.find_by!(visit_id: visits(:visit_two).id)
    OperationStops::RecordStatus.call(operation_stop: stop, status: 'delivered', recorded_at: Time.zone.parse('2026-09-25 11:00'), source: 'mobile')
    line = stop.quantity_lines.find { |row| row[:kind] == 'deliveries' && row[:unit_id].to_s == '1' }
    assert line
    planned = line[:value].to_f
    actual = planned - 1
    stop.update!(actual_quantities: { 'deliveries' => { '1' => actual } })

    get :delivery_note, params: { id: stop.id }

    assert_response :success
    expected = ActionController::Base.helpers.number_with_precision(actual, precision: 2, strip_insignificant_zeros: true)
    planned_s = ActionController::Base.helpers.number_with_precision(planned, precision: 2, strip_insignificant_zeros: true)
    assert_includes response.body, "#{expected}/#{planned_s}"
  end

  test 'show renders photos from the operation stop only' do
    @stop.photos.attach(io: File.open(Rails.root.join('test/fixtures/files/stop_photo.jpg')), filename: 'operation_stop_photo.jpg', content_type: 'image/jpeg')

    get :show, params: { id: @stop.id }

    assert_response :success
    assert_includes response.body, 'operation-stop-documents'
    assert_includes response.body, 'operation_stop_photo.jpg'
  ensure
    @stop.photos.purge
  end

  test 'show renders recipient tracking link when token is still valid' do
    tracking = @operation.operation_delivery_trackings.find_by(destination_id: @stop.destination_id)
    assert tracking.present?

    get :show, params: { id: @stop.id }
    assert_response :success
    assert_includes response.body, delivery_tracking_path(token: tracking.token)
    assert_includes response.body, I18n.t('operations.show.recipient_tracking')

    tracking.update_columns(expires_at: 1.hour.ago)
    get :show, params: { id: @stop.id }
    assert_response :success
    assert_not_includes response.body, delivery_tracking_path(token: tracking.token)
  end

  test 'active delivery tracking resolves via destination snapshot when fk is cleared' do
    tracking = @operation.operation_delivery_trackings.find_by(destination_id: @stop.destination_id)
    assert_equal tracking, @stop.active_delivery_tracking

    @stop.update_columns(destination_id: nil)
    assert_nil @stop.reload.destination_id
    assert_equal tracking.id, @stop.active_delivery_tracking.id
  end
end
