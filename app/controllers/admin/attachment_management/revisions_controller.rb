# Admin attachment revision drafts under /admin/attachments.
class Admin::AttachmentManagement::RevisionsController <
  Admin::AttachmentManagement::BaseController
  include ::AttachmentManagement::RevisionPages

  before_action :find_revision, except: :create
end
