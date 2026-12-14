# frozen_string_literal: true

require 'test_helper'

class Operations::SendDeliveryNoteEmailTest < ActiveSupport::TestCase
  setup do
    @planning = plannings(:planning_one)
    @customer = @planning.customer
    @customer.update!(enable_email_destination: true, company_name: 'Acme')
    @operation = publish_operation!(planning: @planning, date: Date.current)
    @stop = @operation.operation_stops.where(kind: 'visit').order(:index).first
    OperationStops::RecordStatus.call(
      operation_stop: @stop,
      status: 'delivered',
      recorded_at: Time.zone.parse('2026-09-25 11:00'),
      source: 'mobile'
    )
    @stop.update!(destination_snapshot: @stop.destination_snapshot.merge('email' => 'client@example.com'))
    Operations::DeliveryNotePdf.stubs(:call).returns("%PDF-1.4\n%%EOF\n")
  end

  teardown do
    Operation.where(customer_id: @customer.id).delete_all
  end

  test 'sends delivery note pdf to destination email' do
    assert_difference 'ActionMailer::Base.deliveries.size', 1 do
      result = Operations::SendDeliveryNoteEmail.call(operation: @operation, stops: [@stop])
      assert_equal 1, result.sent
      assert_equal 0, result.failed
    end

    mail = ActionMailer::Base.deliveries.last
    assert_includes mail.to, 'client@example.com'
    assert_equal I18n.t('destination_mailer.delivery_note.subject', shipper: 'Acme', locale: :fr), mail.subject
    assert mail.attachments.any? { |a| a.filename.end_with?('.pdf') }
    assert_operator mail.attachments.first.body.to_s, :start_with?, '%PDF'
  end

  test 'records delivery_note_sent without moving status cursor' do
    assert_difference -> { @stop.operation_stop_status_events.where(status: OperationStopStatusEvent::DELIVERY_NOTE_SENT).count }, 1 do
      Operations::SendDeliveryNoteEmail.call(operation: @operation, stops: [@stop])
    end

    event = @stop.operation_stop_status_events.where(status: OperationStopStatusEvent::DELIVERY_NOTE_SENT).order(:id).last
    assert_equal 'backoffice', event.source
    assert_equal 'email', event.payload['channel']
    assert_equal 'client@example.com', event.payload['to']
    assert_equal 'delivered', @stop.reload.status
    assert_nil @stop.last_sent_at
  end

  test 'does not record event when deliver fails' do
    DestinationMailer.stubs(:delivery_note).raises(RuntimeError, 'smtp down')
    Sentry.stubs(:capture_exception) if defined?(Sentry)

    assert_no_difference -> { @stop.operation_stop_status_events.where(status: OperationStopStatusEvent::DELIVERY_NOTE_SENT).count } do
      result = Operations::SendDeliveryNoteEmail.call(operation: @operation, stops: [@stop])
      assert_equal 0, result.sent
      assert_equal 1, result.failed
    end
  end

  test 'counts sent when mail leaves even if timeline write fails' do
    OperationStops::RecordNotification.stubs(:call).raises(RuntimeError, 'db down')
    Sentry.stubs(:capture_exception) if defined?(Sentry)

    assert_difference 'ActionMailer::Base.deliveries.size', 1 do
      result = Operations::SendDeliveryNoteEmail.call(operation: @operation, stops: [@stop])
      assert_equal 1, result.sent
      assert_equal 0, result.failed
    end
  end

  test 'empty stops list sends nothing' do
    assert_no_difference 'ActionMailer::Base.deliveries.size' do
      result = Operations::SendDeliveryNoteEmail.call(operation: @operation, stops: [])
      assert_equal 0, result.sent
    end
  end

  test 'enqueue with no deliverable email returns zero not queued' do
    @stop.update_destination_email!('')
    @stop.destination&.update_columns(email: nil)
    original = Planner::Application.config.delayed_job_use
    Planner::Application.config.delayed_job_use = true
    assert_no_difference 'Delayed::Job.count' do
      result = Operations::SendDeliveryNoteEmail.enqueue(operation: @operation, stops: [@stop])
      assert_equal false, result.queued?
      assert_equal 0, result.sent
    end
  ensure
    Planner::Application.config.delayed_job_use = original
  end

  test 'skips invalid email without raising' do
    @stop.update_destination_email!("a@b.com\nBcc:evil@x.co")
    assert_no_difference 'ActionMailer::Base.deliveries.size' do
      result = Operations::SendDeliveryNoteEmail.call(operation: @operation, stops: [@stop])
      assert_equal 0, result.sent
    end
  end

  test 'continues after a failed stop and reports failed count' do
    other = @operation.operation_stops.where(kind: 'visit').where.not(id: @stop.id).first
    skip 'need a second visit stop' unless other
    OperationStops::RecordStatus.call(
      operation_stop: other,
      status: 'delivered',
      recorded_at: Time.zone.parse('2026-09-25 12:00'),
      source: 'mobile'
    )
    other.update!(destination_snapshot: other.destination_snapshot.merge('email' => 'other@example.com'))

    Operations::DeliveryNotePdf.stubs(:call).returns("%PDF-1.4\n%%EOF\n")
    Operations::DeliveryNotePdf.stubs(:call).with(operation_stop: @stop).raises(RuntimeError, 'weasy boom')
    Sentry.stubs(:capture_exception) if defined?(Sentry)

    assert_difference 'ActionMailer::Base.deliveries.size', 1 do
      result = Operations::SendDeliveryNoteEmail.call(operation: @operation, stops: [@stop, other])
      assert_equal 1, result.sent
      assert_equal 1, result.failed
    end
  end

  test 'skips when email destination is disabled' do
    Customer.where(id: @customer.id).update_all(enable_email_destination: false)
    @stop = OperationStop.find(@stop.id)
    assert_no_difference 'ActionMailer::Base.deliveries.size' do
      result = Operations::SendDeliveryNoteEmail.call(operation: @operation.reload, stops: [@stop])
      assert_equal 0, result.sent
    end
  end

  test 'skips when stop is not delivery note exportable' do
    @stop.update_columns(status: 'intransit')
    assert_no_difference 'ActionMailer::Base.deliveries.size' do
      result = Operations::SendDeliveryNoteEmail.call(operation: @operation, stops: [@stop])
      assert_equal 0, result.sent
    end
  end

  test 'works on historized operations outside the grace window' do
    @operation.update!(status: 'historized', closed_at: 2.days.ago)
    assert_difference 'ActionMailer::Base.deliveries.size', 1 do
      assert_difference -> { @stop.operation_stop_status_events.where(status: OperationStopStatusEvent::DELIVERY_NOTE_SENT).count }, 1 do
        result = Operations::SendDeliveryNoteEmail.call(operation: @operation, stops: [@stop])
        assert_equal 1, result.sent
        assert_equal 0, result.failed
      end
    end
  end

  test 'enqueue runs inline when delayed_job_use is off' do
    original = Planner::Application.config.delayed_job_use
    Planner::Application.config.delayed_job_use = false
    assert_no_difference 'Delayed::Job.count' do
      result = Operations::SendDeliveryNoteEmail.enqueue(operation: @operation, stops: [@stop])
      assert_equal false, result.queued?
      assert_equal 1, result.sent
    end
  ensure
    Planner::Application.config.delayed_job_use = original
  end

  test 'enqueue queues a job when delayed_job_use is on' do
    original = Planner::Application.config.delayed_job_use
    Planner::Application.config.delayed_job_use = true
    assert_difference 'Delayed::Job.count', 1 do
      assert_difference -> { @stop.operation_stop_status_events.where(status: OperationStopStatusEvent::DELIVERY_NOTE_SENT).count }, 1 do
        result = Operations::SendDeliveryNoteEmail.enqueue(operation: @operation, stops: [@stop])
        assert result.queued?
        assert_equal 1, result.sent
      end
    end
    job = Delayed::Job.order(:id).last
    assert_includes job.handler, 'SendDeliveryNoteEmailJob'
  ensure
    Planner::Application.config.delayed_job_use = original
  end

  test 'job perform does not double-record timeline after enqueue' do
    original = Planner::Application.config.delayed_job_use
    Planner::Application.config.delayed_job_use = true
    Operations::SendDeliveryNoteEmail.enqueue(operation: @operation, stops: [@stop])
    assert_no_difference -> { @stop.operation_stop_status_events.where(status: OperationStopStatusEvent::DELIVERY_NOTE_SENT).count } do
      assert_difference 'ActionMailer::Base.deliveries.size', 1 do
        SendDeliveryNoteEmailJob.new(@operation.id, [@stop.id], 'fr').perform
      end
    end
  ensure
    Planner::Application.config.delayed_job_use = original
  end

  test 'enqueue_from_submission skips stops missing from submitted params' do
    other = @operation.operation_stops.where(kind: 'visit').where.not(id: @stop.id).order(:index).first
    skip 'need a second visit stop' unless other
    OperationStops::RecordStatus.call(
      operation_stop: other,
      status: 'delivered',
      recorded_at: Time.zone.parse('2026-09-25 12:00'),
      source: 'mobile'
    )
    other.update!(destination_snapshot: other.destination_snapshot.merge('email' => 'other@example.com'))

    assert_difference 'ActionMailer::Base.deliveries.size', 1 do
      submission = Operations::SendDeliveryNoteEmail.enqueue_from_submission(
        operation: @operation,
        stops: [@stop, other],
        submitted: {
          @stop.id.to_s => { 'email' => 'client@example.com', 'channel' => 'email' }
        }
      )
      refute submission.result.queued?
      assert_equal 1, submission.result.sent
    end
    assert_equal ['client@example.com'], ActionMailer::Base.deliveries.last.to
  end

  test 'enqueue freezes request locale into the job handler' do
    @customer.users.update_all(locale: nil)
    original = Planner::Application.config.delayed_job_use
    Planner::Application.config.delayed_job_use = true
    I18n.with_locale(:fr) do
      Operations::SendDeliveryNoteEmail.enqueue(operation: @operation, stops: [@stop])
    end
    handler = Delayed::Job.order(:id).last.handler
    assert_match(/\blocale:\s*fr\b/, handler)
  ensure
    Planner::Application.config.delayed_job_use = original
  end

  test 'call uses passed locale for mail subject even when I18n.locale differs' do
    @customer.users.update_all(locale: nil)
    @customer.update!(company_name: 'Acme')
    I18n.with_locale(:en) do
      Operations::SendDeliveryNoteEmail.call(operation: @operation, stops: [@stop], locale: :fr)
    end
    mail = ActionMailer::Base.deliveries.last
    assert_equal I18n.t('destination_mailer.delivery_note.subject', shipper: 'Acme', locale: :fr), mail.subject
  end

  test 'job perform sends the pdf' do
    assert_difference 'ActionMailer::Base.deliveries.size', 1 do
      SendDeliveryNoteEmailJob.new(@operation.id, [@stop.id], 'fr').perform
    end
  end

  test 'job perform skips when destination email disabled' do
    Customer.where(id: @customer.id).update_all(enable_email_destination: false)
    assert_no_difference 'ActionMailer::Base.deliveries.size' do
      SendDeliveryNoteEmailJob.new(@operation.id, [@stop.id], 'fr').perform
    end
  end
end
