module Disclosures
  # Base controller for non-admin Disclosures routes. Mixes in DocumentAccess
  # and redirects administrators to the corresponding /admin/disclosures action.
  class BaseController < ::ApplicationController
    include DocumentAccess
    include MovedAdminForm

    private

    # Redirect admin GETs to /admin; refuse non-GET forms without replaying.
    def redirect_admin
      return unless can?(:admin, @document)

      manage = admin_disclosure_manage_document_path(@document)
      return refuse_moved_form(manage) unless request.get? || request.head?

      query = request.query_parameters.slice('compare', 'prepared', 'v', 'flow')
      destination = query.merge(
        controller: "/admin/disclosures/#{controller_name}",
        action: action_name, id: @document,
        number: params[:number], page: params[:page], only_path: true
      )
      redirect_to url_for(destination), status: :temporary_redirect
    end
  end
end
