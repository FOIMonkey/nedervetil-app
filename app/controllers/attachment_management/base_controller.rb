module AttachmentManagement
  # Requester attachment pages (admins use /admin/attachments).
  class BaseController < ::ApplicationController
    include AttachmentAccess
    include MovedAdminForm

    before_action :require_sign_in
    before_action :find_attachment
    before_action :authorize_management

    private

    # Keep page images accessible to admins publishing their own replies.
    def redirect_admin
      return unless can?(:admin, @info_request)
      return if action_name == 'page' &&
                can?(:publish_from_reply, @incoming_message)

      unless request.get? || request.head?
        return refuse_moved_form(admin_manage_attachment_path(@attachment))
      end

      page = request.path_parameters.merge(
        controller: "/admin/attachment_management/#{controller_name}"
      )
      query = request.query_parameters.slice('from', 'inline')
      redirect_to url_for(query.merge(page)), status: :temporary_redirect
    end

    def publish_instead
      if can?(:admin, @info_request) ||
         !can?(:publish_from_reply, @incoming_message)
        return
      end

      redirect_to publish_reply_path(url_title: @info_request.url_title,
                                     message_id: @incoming_message.id)
    end
  end
end
