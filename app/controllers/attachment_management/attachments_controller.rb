module AttachmentManagement
  # Requester attachment management pages.
  class AttachmentsController < BaseController
    include AttachmentPages

    before_action :redirect_admin
    before_action :publish_instead, only: [:show, :redact, :edit_text]
  end
end
