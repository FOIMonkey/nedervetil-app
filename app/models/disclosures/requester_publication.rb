module Disclosures
  # Requester self-publishing path for one-file disclosure documents.
  module RequesterPublication
    Problem = Struct.new(:text, :fix, :pages, keyword_init: true)
    PREPARING = N_('Getting the file ready.').freeze
    WITH_ADMIN = N_('An admin checks this one before it can go public.').freeze

    module_function

    def problems(document, _version = nil)
      return [Problem.new(text: _('It has been erased.'))] if document.erased?
      unless document.servable?
        return [Problem.new(text: _(PREPARING), fix: :wait)]
      end
      if document.foi_attachment&.black_masked?
        return [Problem.new(text: _(WITH_ADMIN), fix: :admin)]
      end

      []
    end

    def publish_all!(documents, user:, progress: nil, **_ignored)
      Blobs::Staging.open(documents.first) do |staging|
        plans = documents.each_with_index.to_h do |document, index|
          check_permission!(document, user)
          prepared =
            if document.listed? || ReviewSubmission.required?(document)
              nil
            else
              check_problems!(document)
              Publication.new(document, user: user).prepare(staging)
            end
          progress&.call(index + 1)
          [document.id, prepared]
        end
        commit_all!(documents, plans, user) do
          yield if block_given?
        end
      end
    end

    def publish!(document, user:, **_ignored)
      publish_all!([document], user: user).first
    end

    def check_permission!(document, user)
      return if Ability.new(user).can?(:publish_own_document, document)

      raise Error::Refused, _('You can’t publish that document now.')
    end

    def check_problems!(document)
      if (problem = problems(document).first)
        raise Error::Refused, "“#{document.title}”: #{problem.text}"
      end
    end

    def commit_all!(documents, plans, user)
      Document.transaction(requires_new: true) do
        ids = documents.map(&:id)
        locked = Document.where(id: ids).order(:id).lock.index_by(&:id)
        attachment_ids = locked.values.map(&:foi_attachment_id)
        attachments = FoiAttachment.where(id: attachment_ids).order(:id).
          lock.index_by(&:id)
        user.reload

        results = ids.map do |id|
          document = locked[id] or
            raise Error::Refused, _('A document is no longer there.')
          attachment = attachments[document.foi_attachment_id]
          document.association(:foi_attachment).target = attachment
          commit_document!(document, plans.fetch(id), user)
        end
        yield
        results
      end
    end

    def commit_document!(document, prepared, user)
      check_permission!(document, user)
      return :published if document.listed?
      return ReviewSubmission.submit!(document, user: user) if
        ReviewSubmission.required?(document)

      check_problems!(document)
      unless prepared
        raise Error::Refused, _('The document changed. Check it again.')
      end

      Publication.new(document, user: user).commit!(prepared)
      :published
    rescue Error::NeedsAdmin => e
      ReviewSubmission.submit!(document, user: user, reason: e.message,
                                         findings: e.findings)
    end

    def publish_or_queue!(document, user, file_revision:)
      authorize = -> {
        check_permission!(document, user.reload)
        unless document.foi_attachment.file_revision == file_revision
          raise Error::Refused, _('The attachment changed. Check it again.')
        end
      }
      authorize.call
      Publication.new(document, user: user).publish!(authorize: authorize)
      :published
    rescue Error::NeedsAdmin => e
      ReviewSubmission.submit!(document, user: user, reason: e.message,
                                         findings: e.findings)
    end

    def pages(numbers)
      n_('page {{pages}}',
         'pages {{pages}}',
         numbers.size,
         pages: Checks.page_list(numbers.sort))
    end
  end
end
