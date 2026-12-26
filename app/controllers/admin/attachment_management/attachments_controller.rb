# Admin attachment management pages under /admin/attachments.
class Admin::AttachmentManagement::AttachmentsController <
  Admin::AttachmentManagement::BaseController
  include ::AttachmentManagement::AttachmentPages
end
