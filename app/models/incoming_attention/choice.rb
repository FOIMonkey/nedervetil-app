module IncomingAttention
  # The requester's call on one reply's AI reading: it needs their attention,
  # or it is routine.
  module Choice
    VALUES = %w[attention routine].freeze

    # Returns the reply. The request and the reply are checked again under
    # the request's lock, against a transfer of either.
    def self.record!(request, message_id, value, ability:)
      message = nil
      request.with_lock do
        unless Config.enabled? && request.is_actual_owning_user?(ability.user)
          raise CanCan::AccessDenied
        end

        ability.authorize!(:read, request)
        message = request.incoming_messages.lock.find(message_id)
        message.info_request = request
        ability.authorize!(:read, message)
        row = Prediction.ensure_for(message) or raise CanCan::AccessDenied

        row.with_lock do
          raise CanCan::AccessDenied unless row.info_request_id == request.id
          return message if row.status == 'stale'

          row.update_columns(attention_override: value)
        end
        if value == 'attention' &&
           !Effective.reviewed?(message, prediction: row)
          request.update!(awaiting_description: true)
        end
      end
      Classification.apply(request) if value == 'routine'
      queue_outcome_after_commit(message) if value == 'attention'
      message
    end

    def self.queue_outcome_after_commit(message)
      ActiveRecord.after_all_transactions_commit do
        Current.without_memo do
          Outcome.queue(Prediction.for_message(message), message)
        end
      end
    end
    private_class_method :queue_outcome_after_commit
  end
end
