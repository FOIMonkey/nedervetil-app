module RequestJourney
  # Step-by-step inbox request flow (who, subject, write, review) mixed into
  # AlaveteliPro::InfoRequestsController.
  module ProRequestSteps
    extend ActiveSupport::Concern

    DESTINATIONS = %w[home about topics documents authorities search].freeze

    included do
      helper_method :request_journey_page_choices, :request_journey_form
    end

    private

    # Overrides URL choices for RequestJourney::NavigationHelper; nil keys
    # clear values no longer present on the form.
    def request_journey_page_choices
      return {} unless @info_request

      # A copied title is private. Only carry wording that was already
      # public URL context, never a submitted subject.
      public_subject = @subject.presence unless @copied || request.post?
      { subject: public_subject,
        public_body: @info_request.public_body&.url_name,
        draft_id: (@draft_info_request.id if @draft_info_request&.persisted?),
        step: draft_return_step,
        question: (params[:question].presence unless request.post?),
        from: @copied&.id,
        journey: { 'topic' => nil, 'nation' => nil, 'holder' => nil }.
          merge(@journey_context || {}) }
    end

    def draft_return_step
      @step.to_s if @draft_info_request&.persisted? &&
                    %i[who subject].include?(@step)
    end

    # Active form submitted by the nav menu to preserve unsaved fields.
    def request_journey_form
      return if @info_request.nil? || @info_request.persisted?

      step = @step || :write
      return unless %i[subject write].include?(step)

      { id: "#{step}_form", step: step.to_s, method: :post }
    end

    def start_journey
      @info_request.public_body = @public_body if @public_body
      check_public_body_is_requestable
      return if performed?

      set_journey_context
      if params[:from].present?
        candidate = current_user.info_requests.find_by(id: params[:from])
        @copied = candidate if candidate && can?(:read, candidate)
      end
      @subject = subject_from_params
      @step = journey_step
      return check_new_subject if new_publication_check?

      handle_step_navigation
      return if performed?

      prepare_step
      return unless @step == :write

      start_letter
      persist_initial_letter unless @draft_info_request.persisted?
    end

    def new_publication_check?
      request.post? && @draft_info_request.new_record? &&
        @step == :subject && params[:check].present? &&
        !params[:journey_destination].in?(DESTINATIONS)
    end

    # Show matches on the original form without saving a search. If there
    # are none, open Write once, outside the frame, with an owned draft.
    def check_new_subject
      prepare_step
      frame = turbo_frame_request_id == 'publication-check'
      if @step == :write
        save_subject
        return head :created, location: editor_path if frame

        redirect_to editor_path, status: :see_other
      elsif frame
        render partial: 'alaveteli_pro/info_requests/publication_check'
      end
    end

    def handle_step_navigation
      submitted = request.post? && params.key?(:subject)
      save_subject if submitted
      return leave_early_step if params[:journey_destination].in?(DESTINATIONS)
      return unless submitted && @draft_info_request.persisted?

      # Reloading the new page must not resubmit or duplicate the draft.
      redirect_to new_alaveteli_pro_info_request_path(
        draft_id: @draft_info_request.id, step: @step,
        check: ('1' if params[:check].present?), from: @copied&.id
      ), status: :see_other
    end

    # Starting to write, switching authority and leaving via the menu
    # need a private return path. Keep edits to existing drafts too.
    def save_subject
      body = @info_request.public_body
      return unless body
      return if @subject.blank? && @draft_info_request.new_record?

      draft = @draft_info_request
      if draft.new_record?
        start_letter
        draft.user = current_user
        draft.body = @outgoing_message.body
      elsif draft.public_body != body
        update_draft_greeting(draft, body)
      end
      draft.assign_attributes(title: @subject, public_body: body,
                              journey_context: @journey_context)
      if draft.new_record?
        @draft_info_request = initial_draft(draft)
      elsif draft.changed?
        draft.save!
      end
    end

    def update_draft_greeting(draft, body)
      middle = RequestLetter.split(draft.body, draft.public_body&.name,
                                   current_user.name)
      return unless middle

      draft.body = RequestLetter.join(middle, body.name, current_user.name)
    end

    # Back can restore the original form without its draft ID. A menu exit
    # or authority change can replay it just as easily as Write.
    # Keep just the last ID in the session. Never overwrite an edited draft
    # or look up private wording in SQL to recognise a retry.
    def initial_draft(candidate)
      if (id = session[:last_started_draft_id])
        previous = current_user.draft_info_requests.find_by(id: id)
        fields = %i[public_body_id title body journey_context]
        if previous && previous.created_at == previous.updated_at &&
           previous.slice(*fields) == candidate.slice(*fields)
          return previous
        end
      end

      candidate.save!
      session[:last_started_draft_id] = candidate.id
      candidate
    end

    def leave_early_step
      destination = params[:journey_destination]
      choices = if @draft_info_request.persisted?
                  { draft_id: @draft_info_request.id,
                    step: @step == :who ? 'who' : 'subject' }
                else
                  helpers.request_journey_choices.except(:subject)
                end
      redirect_to destination_path(destination, choices), status: :see_other
    end

    def subject_from_params
      subject =
        if params.key?(:subject) || params.key?(:question)
          (params[:subject] || params[:question]).to_s.strip.
            first(InfoRequest::MAX_TITLE_LENGTH)
        else
          @info_request.title.presence || @copied&.title.to_s
        end
      if params.key?(:question) && !params.key?(:subject)
        subject = RequestLetter.subject(subject)
      end
      subject
    end

    def prepare_step
      if @step == :who
        @authority_query = params[:query].to_s.strip.first(200)
        if @authority_query.present?
          @authority_results = authority_results(@authority_query)
        end
      elsif @step == :subject && params[:check].present? && @subject.present?
        @suggestions =
          RequestJourney::Suggestions.new(@info_request.public_body, @subject)
        @step = :write unless @suggestions.any?
      end
    end

    def set_journey_context
      @journey_context = RequestJourney::Context.new(
        params[:journey] || @draft_info_request&.journey_context || {}
      ).values
    end

    def journey_step
      return params[:journey_step].to_sym if step_named?
      return :who if authority_needed?
      return :subject if subject_needed?
      return :write if ready_to_write?

      :subject
    end

    def step_named?
      %w[who subject write].include?(params[:journey_step]) &&
        (@info_request.public_body || params[:journey_step] == 'who')
    end

    def authority_needed?
      params[:change].present? || params[:step] == 'who' ||
        @info_request.public_body.nil?
    end

    def subject_needed?
      params[:step] == 'subject' || @subject.blank? ||
        params[:check].present?
    end

    def ready_to_write?
      params[:step] == 'write' || params[:go].present? ||
        @draft_info_request&.persisted? || @copied
    end

    def start_letter
      @info_request.title = @subject
      return if @draft_info_request&.persisted?

      middle =
        if @copied
          old = @copied.outgoing_messages.first&.body.to_s
          RequestLetter.split(old,
                              @copied.public_body.name,
                              current_user.name) || old
        else
          # Carry over a topic question if given; never prefill from subject.
          params[:question].to_s.strip.first(Topics::Suggestions::MAX_TEXT)
        end
      @outgoing_message.body = RequestLetter.join(
        middle,
        @info_request.public_body.name,
        current_user.name
      )
    end

    # The edit form always carries an owned draft ID. An expired session can
    # therefore return to that draft without replaying a submitted form.
    def persist_initial_letter
      @draft_info_request = current_user.draft_info_requests.create!(
        title: @info_request.title, body: @outgoing_message.body,
        public_body: @info_request.public_body,
        journey_context: @journey_context
      )
      redirect_to editor_path
    end

    def editor_path
      new_alaveteli_pro_info_request_path(
        draft_id: @draft_info_request.id, step: 'write', from: @copied&.id
      )
    end

    def save_letter
      request_params = params[:info_request]
      unless request_params.respond_to?(:key?) &&
             params[:outgoing_message].respond_to?(:key?)
        return
      end

      draft = if params[:draft_id].present?
                current_user.draft_info_requests.find(params[:draft_id])
              else
                current_user.draft_info_requests.new
              end
      @draft_info_request = draft
      set_journey_context
      body = PublicBody.visible.find_by(id: request_params[:public_body_id])
      letter = params[:outgoing_message]
      text = if letter.key?(:letter)
               RequestLetter.join(letter[:letter],
                                  body&.name,
                                  current_user.name)
             else
               letter[:body].to_s
             end
      draft.assign_attributes(title: request_params[:title].to_s,
                              public_body: body,
                              body: text,
                              journey_context: @journey_context)
      draft.save!(validate: false)
      params[:draft_id] = draft.id.to_s
      redirect_after_save(draft)
    end

    def redirect_after_save(draft)
      if params[:review].present?
        redirect_to preview_new_alaveteli_pro_info_request_path(
          draft_id: draft.id
        )
      elsif params[:journey_step] == 'publications'
        redirect_to new_alaveteli_pro_info_request_path(
          draft_id: draft.id,
          step: 'subject',
          check: 1
        )
      elsif %w[who subject write].include?(params[:journey_step])
        redirect_to new_alaveteli_pro_info_request_path(
          draft_id: draft.id,
          step: params[:journey_step]
        )
      elsif DESTINATIONS.include?(params[:journey_destination])
        destination = params[:journey_destination]
        flash[:notice] = _('Draft saved.') if destination == 'search'
        redirect_to destination_path(destination, { draft_id: draft.id })
      elsif params[:save_draft].present?
        redirect_to new_alaveteli_pro_info_request_path(draft_id: draft.id),
                    notice: _('Draft saved.')
      end
    end

    def destination_path(destination, choices)
      options = { request_choice: choices.presence }.compact
      case destination
      when 'search' then site_search_path(options)
      when 'home' then alaveteli_pro_dashboard_path(options)
      when 'about'
        # The theme's help pack, when it has one.
        if HelpSite.pack?
          help_home_path(options)
        else
          help_about_path(options)
        end
      when 'topics' then topics_path(options)
      when 'documents' then disclosure_documents_path(options)
      when 'authorities' then authority_groups_path(options)
      end
    end

    def authority_results(query)
      # Pre-filter requestable and topic scopes before LIMIT; is_requestable?
      # remains the final check (accounting for override addresses).
      ids = typeahead_search(query,
                             model: PublicBody,
                             exclude_tags: %w[defunct not_apply]).
        results.map { |result| result[:model].id }
      scope = PublicBody.visible.
              with_translations(AlaveteliLocalization.locale).
              where('public_body_translations.name ILIKE :q OR ' \
                    'public_body_translations.short_name ILIKE :q OR ' \
                    'public_bodies.id IN (:ids)',
                    q: "%#{PublicBody.sanitize_sql_like(query)}%",
                    ids: ids).
              not_defunct.foi_applies.
              where("COALESCE(public_body_translations.request_email, '') " \
                    "NOT IN ('', 'blank')")
      if (holder = @journey_context['holder'])
        scope = scope.where(id: PublicBody.with_tag(holder).select(:id))
      end
      nation = @journey_context['nation']
      if nation == 'england'
        (Topics::Topic::NATIONS.keys - ['england']).
          flat_map { |other| Topics::Holds.nation_tags(other) }.
          each do |tag|
            scope = scope.where.not(id: PublicBody.with_tag(tag).select(:id))
          end
      elsif nation
        scope = scope.where(
          id: Topics::Holds.nation_tags(nation).
            map { |tag| PublicBody.with_tag(tag) }.reduce(:or).select(:id)
        )
      end
      # Combining substring matches with typeahead IDs loses their order.
      scope.order_by_name_match(query).limit(20).
        preload(:tags, :translations).to_a.select(&:is_requestable?)
    end
  end
end
