module AttachmentManagement
  # Shared lookup, authorisation, URL helpers, and file delivery for requester
  # and admin attachment management controllers.
  module AttachmentAccess
    extend ActiveSupport::Concern
    include FileDelivery

    included do
      # Editors hold unsaved state on the page and rely on full-load
      # beforeunload prompts (doc/FORK.md).
      turbo_drive false

      helper_method :redact_only?, :attachment_editor_path,
                    :attachment_drafts_path, :attachment_draft_path
    end

    private

    # Resolve relative to the active controller so admin links stay in /admin.
    def attachment_editor_path(action = :show, **query)
      url_for(query.merge(controller: 'attachments', action: action,
                          attachment_id: @attachment.id, only_path: true))
    end

    def attachment_drafts_path
      url_for(controller: 'revisions', action: :create,
              attachment_id: @attachment.id, only_path: true)
    end

    def attachment_draft_path(revision, action = :show, **query)
      url_for(query.merge(controller: 'revisions', action: action,
                          attachment_id: @attachment.id, id: revision.id,
                          only_path: true))
    end

    def sign_in_reason
      { web: _('To manage an attachment'),
        email: _('Then you can manage the attachment.'),
        email_subject: _('Sign in to manage an attachment') }
    end

    def find_attachment
      @attachment = FoiAttachment.find_by(id: params[:attachment_id]) or
        raise ActiveRecord::RecordNotFound
      @incoming_message = @attachment.incoming_message
      @info_request = @attachment.info_request
    end

    # Return 404 for unauthorised users and unknown IDs alike.
    def authorize_management
      raise ActiveRecord::RecordNotFound unless
        can?(:manage_attachment, @attachment)
    end

    def redact_only?
      !can?(:replace_attachment, @attachment)
    end

    def attachment_available?
      !@attachment.erased? && !@attachment.masking_failed? &&
        @attachment.file.attached?
    end

    def attachment_bytes
      @attachment_bytes ||= @attachment.body.to_s
    end

    def attachment_sha256
      @attachment_sha256 ||= Digest::SHA256.hexdigest(attachment_bytes)
    end

    def attachment_previews
      @attachment_previews ||= Previews.new(
        attachment_id: @attachment.id,
        sha256: attachment_sha256,
        content_type: @attachment.content_type
      ) { attachment_bytes }
    end

    def attachment_text
      convert_string_to_utf8(attachment_bytes.dup, 'UTF-8').string
    end

    def capabilities
      @capabilities ||= Capabilities.new(@attachment)
    end

    def send_file_bytes(bytes, filename:, content_type:, inline: false)
      # PDF previews retain the application CSP instead of the file sandbox.
      csp = (FileDelivery::ATTACHMENT_CSP unless
               content_type == 'application/pdf')
      send_file_content(bytes, filename: filename, content_type: content_type,
                               inline: inline, csp: csp)
    end

    def send_png(path)
      send_png_content(path: path.to_s)
    end

    def page_param
      Integer(params[:page], exception: false) ||
        raise(ActiveRecord::RecordNotFound)
    end
  end
end
