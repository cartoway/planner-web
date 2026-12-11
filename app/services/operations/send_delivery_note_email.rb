# frozen_string_literal: true

module Operations
  class SendDeliveryNoteEmail
    # sent = delivered or queued count; failed = PDF/mail errors (inline only).
    Result = Struct.new(:queued, :sent, :failed, keyword_init: true) do
      def queued?
        queued
      end
    end

    # Controller entry: persist submitted emails, opt-in select, enqueue/send.
    Submission = Struct.new(:result, :invalid_count, keyword_init: true)

    def self.deliverable_stops(stops)
      Array(stops).select(&:delivery_note_emailable?)
    end

    def self.enqueue_from_submission(operation:, stops:, submitted:)
      submitted = normalize_submitted(submitted)
      invalid_ids = persist_emails!(stops, submitted)
      sendable = select_sendable(stops, submitted, invalid_ids)
      Submission.new(
        result: enqueue(operation: operation, stops: sendable),
        invalid_count: invalid_ids.size
      )
    end

    # Enqueue when Delayed Job is enabled; otherwise run inline (tests).
    # With DJ: record timeline/already_sent up front so the modal toggle works
    # before the worker runs (job then sends with record: false).
    def self.enqueue(operation:, stops:)
      list = deliverable_stops(stops)
      return Result.new(queued: false, sent: 0, failed: 0) if list.empty?

      locale = SendDestinationEmail.mail_locale(operation.customer)
      if Planner::Application.config.delayed_job_use
        list.each { |stop| record_sent!(stop, to: stop.destination_email) }
        Delayed::Job.enqueue(SendDeliveryNoteEmailJob.new(operation.id, list.map(&:id), locale.to_s))
        Result.new(queued: true, sent: list.size, failed: 0)
      else
        call(operation: operation, stops: list, locale: locale)
      end
    end

    def self.call(operation:, stops:, locale: nil, record: true)
      list = deliverable_stops(stops)
      return Result.new(queued: false, sent: 0, failed: 0) if list.empty?

      locale = locale.presence || SendDestinationEmail.mail_locale(operation.customer)
      sent = 0
      failed = 0

      I18n.with_locale(locale) do
        list.each do |stop|
          begin
            email = stop.destination_email
            pdf = DeliveryNotePdf.call(operation_stop: stop)
            DestinationMailer.delivery_note(
              operation_stop: stop,
              email: email,
              pdf: pdf
            ).deliver_now
            sent += 1
            record_sent_safely!(stop, to: email) if record
          rescue StandardError => e
            failed += 1
            Rails.logger.warn("send_delivery_note_email failed stop=#{stop.id}: #{e.class}: #{e.message}\n#{e.backtrace&.first(5)&.join("\n")}")
            Sentry.capture_exception(e) if defined?(Sentry)
          end
        end
      end

      Result.new(queued: false, sent: sent, failed: failed)
    end

    def self.normalize_submitted(submitted)
      return {} if submitted.blank?

      submitted.to_h.each_with_object({}) do |(id, row), out|
        next unless row.respond_to?(:to_h)

        out[id.to_s] = (row.respond_to?(:to_unsafe_h) ? row.to_unsafe_h : row.to_h).stringify_keys
      end
    end
    private_class_method :normalize_submitted

    # Persists valid emails; returns ids whose submitted email was invalid.
    def self.persist_emails!(stops, submitted)
      return [] if submitted.blank?

      invalid_ids = []
      by_id = Array(stops).index_by { |stop| stop.id.to_s }
      OperationStop.transaction do
        submitted.each do |id, row|
          stop = by_id[id.to_s]
          next unless stop
          next unless row.is_a?(Hash) && row.key?('email')

          email = row['email'].to_s.strip
          if email.present? && !EmailListFormat.valid_list?(email)
            invalid_ids << stop.id
            next
          end

          stop.update_destination_email!(email)
        end
      end
      invalid_ids
    end
    private_class_method :persist_emails!

    # Opt-in like transmit_destinations: missing row or channel none → skip.
    def self.select_sendable(stops, submitted, invalid_ids)
      invalid = Array(invalid_ids)
      list = Array(stops)
      return list if submitted.blank?

      list.select { |stop|
        row = submitted[stop.id.to_s]
        next false unless row.is_a?(Hash)

        channel = row['channel'].presence || 'none'
        channel != 'none' && !invalid.include?(stop.id)
      }
    end
    private_class_method :select_sendable

    # Timeline only — do not touch last_sent_* (tracking email/SMS cursor).
    def self.record_sent!(stop, to:)
      OperationStops::RecordNotification.call(
        operation_stop: stop,
        status: OperationStopStatusEvent::DELIVERY_NOTE_SENT,
        channel: 'email',
        to: to,
        mark_sent: false
      )
    end
    private_class_method :record_sent!

    # Mail already left: never count a timeline write failure as a send failure.
    def self.record_sent_safely!(stop, to:)
      record_sent!(stop, to: to)
    rescue StandardError => e
      Rails.logger.warn("delivery_note_sent event failed stop=#{stop.id}: #{e.class}: #{e.message}")
      Sentry.capture_exception(e) if defined?(Sentry)
    end
    private_class_method :record_sent_safely!
  end
end
