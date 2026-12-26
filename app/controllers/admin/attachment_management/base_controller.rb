# Base controller for admin attachment management under /admin/attachments,
# reusing requester views and actions behind admin authentication.
class Admin::AttachmentManagement::BaseController < AdminController
  include ::AttachmentManagement::AttachmentAccess

  # Render attachment management views inside the public layout.
  layout 'default'
  helper_method :admin_page?

  before_action :find_attachment
  before_action :authorize_management
  before_action :authorize_admin

  # Resolve templates from app/views/attachment_management/.
  def self.local_prefixes
    [controller_path.delete_prefix('admin/')]
  end
  private_class_method :local_prefixes

  private

  # Public layout puts notices below the page band and omits the Jump modal.
  def admin_page?
    false
  end

  # Permissions require a user even with external admin authentication.
  def authenticate
    return require_sign_in unless authenticated?

    super
  end

  def authorize_admin
    raise ActiveRecord::RecordNotFound unless can?(:admin, @info_request)
  end
end
