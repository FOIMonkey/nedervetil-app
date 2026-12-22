module Disclosures
  # Private job receipts for the requester publication steps.
  module ReplyWork
    include DocumentProgress

    NOTE_LIMIT = 500

    def work
      documents = Document.where(incoming_message: @message,
                                 info_request: @info_request)
      work = DocumentWork.where(user: current_user, document: documents).
        where(kind: %w[publish redact hide_name name_check]).
        find(params[:work_id])
      show_document_work(work, work_path(work)) { finish_work(work) }
    end

    private

    def queue_document_work(kind, documents, input: {}, seen: nil)
      work = DocumentWork.enqueue!(kind, documents, user: current_user,
                                                    input: input, seen: seen)
      redirect_to work_path(work), status: :see_other
    end

    def changed_since_seen(seen)
      redirect_with(publish_reply_check_path(**reply_args),
                    error: Seen.requester_message(seen))
    end

    def work_path(work)
      publish_reply_work_path(**reply_args, work_id: work.id)
    end

    def finish_work(work)
      check = publish_reply_check_path(**reply_args)
      return redirect_to(check) if work.kind == 'name_check'

      if work.kind == 'redact'
        edit = publish_reply_redact_path(**reply_args, id: work.document)
        return refused(edit,
Error::Refused.new(document_work_error(work))) unless
          work.succeeded?

        if (revision_id = work.result['revision_id'])
          return redirect_to publish_reply_redact_path(
            **reply_args, id: work.document, from: revision_id
          )
        end
        return redirect_with(check, notice: work.result['notice'])
      end

      if work.succeeded?
        redirect_with(publish_reply_published_path(**reply_args),
                      notice: work.result['notice'])
      else
        refused(check, Error::Refused.new(document_work_error(work)))
      end
    end

    def redaction_params
      fields = %i[kind boxes text parent_id reason]
      input = params.slice(*fields).permit(*fields).to_h
      if input['text'].to_s.bytesize > AttachmentManagement.max_bytes ||
         input['boxes'].to_s.bytesize > AttachmentManagement.max_bytes
        raise Error::Refused, _('That redaction is too large.')
      end

      input.merge('kind' => input['kind'].to_s,
                  'reason' => input['reason'].to_s.truncate(NOTE_LIMIT))
    end
  end
end
