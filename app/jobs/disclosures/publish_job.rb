module Disclosures
  # User-initiated publication and redaction, including all converter work.
  class PublishJob < DocumentWorkJob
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
      authorize = -> {
        require_permission!(:publish_document, user.reload, document)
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

    def require_permission!(action, user, document)
      return if document && Ability.new(user).can?(action, document)

      raise Error::Refused, _('You can’t make that change now.')
    end
  end
end
