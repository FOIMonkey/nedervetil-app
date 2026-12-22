# Validates classic request drafts before sign-in handoff or inbox transfer.
module RequestDraftChecks
  private

  def check_draft_fields
    [:info_request, :outgoing_message].each do |field|
      value = params[field]
      next if value.nil? || value.is_a?(ActionController::Parameters)

      return render_form_refused(:unprocessable_content)
    end
  end

  def oversized_draft_field
    PendingRequestDraft.oversized_field(
      title: params.dig(:info_request, :title),
      body: params.dig(:outgoing_message, :body)
    )
  end

  def add_draft_size_errors(field)
    # Report length overflow without running full validations on large pastes.
    RequestLetter::Length.validate(
      @outgoing_message, @outgoing_message.raw_body, RequestLetter::Length::REQUEST
    )
    if field == :title
      @info_request.errors.add(:title,
        _('This draft has not been saved. Shorten the summary to ' \
          '{{count}} characters or fewer.',
          count: InfoRequest::MAX_TITLE_LENGTH))
    elsif @outgoing_message.errors[:body].empty?
      @outgoing_message.errors.add(:body,
        _('Draft not saved. Remove extra spaces or blank lines at the ' \
          'start or end of your request and try again.'))
    end
  end
end
