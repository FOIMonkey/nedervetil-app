module Disclosures
  # Signed snapshot of the document revision, publication state, and requester
  # events rendered on a publish page, preventing stale approvals.
  module Seen
    # Requester events that invalidate a stale admin approval.
    REQUESTER_ACTIONS = %w[review_requested publication_unwanted
                           hide_requested].freeze
    PURPOSE = 'disclosures_seen'.freeze

    ADMIN_EDITED = N_('An administrator has updated this file since you ' \
                      'last reviewed it. Please check the latest version ' \
                      'before sharing.').freeze
    CHANGED = N_('This file has changed since you last reviewed it. Please ' \
                 'check the latest version before sharing.').freeze
    OBJECTED = N_('The requester said they no longer want it published ' \
                  'after you opened this page. Check it, then publish if ' \
                  'you still want to.').freeze
    ADMIN_CHANGED = N_('This document changed after you opened this page. ' \
                       'Check its current state below, then publish again ' \
                       'if you still want to.').freeze

    State = Data.define(:source, :event_id, :revision_id)

    Check = Data.define(:seen, :stale) do
      def current? = stale.empty?

      def sources = seen.transform_values(&:source)

      def event_id(document) = seen.fetch(document.id).event_id
    end

    module_function

    def check(documents, params)
      seen = documents.to_h { |document| [document.id, read(params, document)] }
      stale = documents.reject do |document|
        current?(seen[document.id], document)
      end
      Check.new(seen, stale)
    end

    def current?(seen, document)
      return false unless seen

      seen.source == SourceRevision.key(document) &&
        seen.event_id == latest_event_id(document)
    end

    def requester_message(check)
      edited = check.stale.any? do |document|
        edited_by_admin_since?(document, check.seen[document.id])
      end
      _(edited ? ADMIN_EDITED : CHANGED)
    end

    def admin_message(check, document)
      seen = check.seen[document.id]
      if seen && objected_since?(document, seen.event_id)
        _(OBJECTED)
      else
        _(ADMIN_CHANGED)
      end
    end

    # Sign the preloaded file and event IDs rendered in the preview rather than
    # re-querying.
    def token(document)
      event = document.events.reverse_each.find do |entry|
        REQUESTER_ACTIONS.include?(entry.action)
      end
      revisions = document.foi_attachment&.applied_revisions
      state = [SourceRevision.key(document), event&.id.to_i,
               revisions.to_a.map(&:id).max.to_i]
      verifier.generate(state, purpose: purpose(document))
    end

    def tokens(documents)
      documents.to_h { |document| [document.id, token(document)] }
    end

    def read(params, document)
      tokens = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params
      return unless tokens.is_a?(Hash)

      values = verifier.verified(tokens[document.public_id].to_s,
                                 purpose: purpose(document))
      State.new(*values) if values.is_a?(Array) && values.size == 3
    end

    # Fresh queries: callers hold the document lock or have just loaded it.
    def latest_event_id(document)
      Event.where(document_id: document.id, action: REQUESTER_ACTIONS).
        maximum(:id).to_i
    end

    def objected_since?(document, event_id)
      Event.where(document_id: document.id,
                  action: ReviewSubmission::UNWANTED).
        exists?(['id > ?', event_id.to_i])
    end

    # True only when another user applied an edit since seen (false for
    # automated changes such as censor masking, so callers use neutral wording).
    def edited_by_admin_since?(document, seen)
      requester = document.requester_id
      applied_revisions(document).where('id > ?', seen&.revision_id.to_i).
        includes(:applied_by, :user).any? do |revision|
          editor = revision.applied_by || revision.user
          editor && editor.id != requester && editor.is_admin?
        end
    end

    def applied_revisions(document)
      AttachmentManagement::Revision.
        where(foi_attachment_id: document.foi_attachment_id,
              status: 'applied')
    end

    def verifier
      Rails.application.message_verifier(PURPOSE)
    end

    def purpose(document)
      "#{PURPOSE}:#{document.public_id}"
    end
  end
end
