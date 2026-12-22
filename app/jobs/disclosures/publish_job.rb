module Disclosures
  # User-initiated publication and redaction, including all converter work.
  class PublishJob < DocumentWorkJob
    PAUSED_FOR_OBJECTION = N_('Not published. The requester said they no ' \
                              'longer want it published after you chose ' \
                              'Publish. It stays private and waiting for ' \
                              'review. Check it, then publish again if you ' \
                              'still want to.').freeze
    PAUSED_FOR_REQUESTER = N_('Not published. The requester asked for ' \
                              'something after you chose Publish. It stays ' \
                              'private and waiting for review. Check it, ' \
                              'then publish again if you still want to.').
      freeze

    private

    def process(work, documents)
      user = work.user
      document = documents.first
      case work.kind
      when 'publish'
        publish_all(work, user, documents)
      when 'admin_publish'
        publish_as_admin(work, user, document)
      when 'hide_name'
        hide_name(work, user, document)
      when 'redact'
        redact(work, user, document)
      else
        raise Error::Refused, _('Unknown document action.')
      end
    end

    def publish_all(work, user, documents)
      progress = work.method(:progress!) if documents.many?
      RequesterPublication.publish_all!(
        documents, user: user, progress: progress
      ) do
        work.finish!
      end
    end

    def publish_as_admin(work, user, document)
      require_permission!(:publish_document, user, document)
      # Jobs enqueued before seen_event tracking default to 0.
      seen_event = work.input.fetch(:seen_event, 0)
      authorize = -> {
        require_permission!(:publish_document, user.reload, document)
        check_requester_events!(document, seen_event)
      }
      expected = work.sources.fetch(document.id.to_s)
      publication = Publication.new(document, user: user)
      publication.publish!(authorize: authorize, expected: expected) do
        notice = _('Published for the requester. It is now public.')
        work.finish!(notice: notice)
      end
    end

    def hide_name(work, user, document)
      require_permission!(:redact_document, user, document)
      require_permission!(:publish_own_document, user, document)
      notice = NameMask.hide_for_requester!(
        document.foi_attachment, user: user, document: document
      ) do |locked|
        work.lock_attempt!
        require_permission!(:redact_document, user.reload, locked)
        require_permission!(:publish_own_document, user, locked)
      end
      work.finish!(notice: notice)
    end

    def redact(work, user, document)
      require_permission!(:redact_document, user, document)
      result = RequesterRedaction.new(document, user: user,
                                                ability: Ability.new(user)).
        apply!(**work.input) do |locked|
          work.lock_attempt!
          require_permission!(:redact_document, user.reload, locked)
        end
      work.finish!(notice: result.notice, revision_id: result.continue_from&.id)
    end

    # Called under document lock (shared with requester mutations).
    def check_requester_events!(document, seen_event)
      return if Seen.latest_event_id(document) == seen_event.to_i

      if Seen.objected_since?(document, seen_event)
        raise Error::Refused, _(PAUSED_FOR_OBJECTION)
      end

      raise Error::Refused, _(PAUSED_FOR_REQUESTER)
    end

    def require_permission!(action, user, document)
      return if document && Ability.new(user).can?(action, document)

      raise Error::Refused, _('You can’t make that change now.')
    end
  end
end
