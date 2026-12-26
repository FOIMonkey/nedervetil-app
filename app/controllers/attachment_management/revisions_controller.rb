module AttachmentManagement
  # Requester attachment revision drafts.
  class RevisionsController < BaseController
    include RevisionPages

    before_action :redirect_admin
    before_action :publish_instead, except: :page
    before_action :find_revision, except: :create
  end
end
