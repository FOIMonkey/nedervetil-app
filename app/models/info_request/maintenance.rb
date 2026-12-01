# Batch operations for response restrictions and overdue events.
class InfoRequest::Maintenance
  def initialize(request_model = InfoRequest)
    @request_model = request_model
  end

  def reject_incoming_at_mta(options)
    query = request_model.where(
      updated_at: ...options[:age_in_months].months.ago,
      rejected_incoming_count: options[:rejection_threshold]..,
      allow_new_responses_from: 'nobody',
      reject_incoming_at_mta: false
    ).where.not(url_title: 'holding_pen')

    yield query.pluck(:id) if block_given?

    if options[:dryrun]
      0
    else
      query.update_all(reject_incoming_at_mta: true)
    end
  end

  def stop_new_responses_on_old_requests
    old_requests = request_model.
      where(allow_new_responses_from: 'anybody').
      where.not(url_title: 'holding_pen').
      updated_before(
        request_model.requests_old_after_months.months.ago.to_date
      ).distinct
    restrict_responses(old_requests, 'authority_only')

    very_old_requests = request_model.
      where(allow_new_responses_from: %w[anybody authority_only]).
      where.not(url_title: 'holding_pen').
      updated_before(
        request_model.requests_very_old_after_months.months.ago.to_date
      ).distinct
    restrict_responses(very_old_requests, 'nobody')
  end

  def log_overdue_event_type(event_type)
    date_field = case event_type
                 when 'overdue'
                   'date_response_required_by'
                 when 'very_overdue'
                   'date_very_overdue_after'
                 else
                   raise ArgumentError, "Event type #{event_type} not handled"
                 end

    query =
      request_model.where(["awaiting_description = ?
              AND described_state = ?
              AND #{date_field} < ?
              AND NOT EXISTS (SELECT 1
              FROM info_request_events
              WHERE info_request_id = info_requests.id
              AND event_type = ?
              AND created_at > info_requests.#{date_field})",
                           false,
                           'waiting_response',
                           Time.zone.today,
                           event_type])

    query.find_each(batch_size: 100) do |info_request|
      # Date to DateTime representing beginning of day
      created_at = info_request.send(date_field).beginning_of_day + 1.day
      event = info_request.log_event(
        event_type,
        { event_created_at: Time.zone.now },
        created_at: created_at
      )
      info_request.user.notify(event) if info_request.use_notifications?
    end
  end

  private

  attr_reader :request_model

  def restrict_responses(requests, allowed_responses)
    requests.find_in_batches do |batch|
      batch.each do |info_request|
        old_allow_new_responses_from = info_request.allow_new_responses_from
        info_request.update_column(:allow_new_responses_from, allowed_responses)

        info_request.log_event(
          'edit',
          old_allow_new_responses_from: old_allow_new_responses_from,
          allow_new_responses_from: info_request.allow_new_responses_from,
          editor: 'InfoRequest.stop_new_responses_on_old_requests'
        )
      end
    end
  end
end
