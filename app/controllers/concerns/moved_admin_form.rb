# Redirects admin form submissions sent to requester URLs back to the /admin
# equivalent without replaying them (per-form CSRF tokens are URL-scoped).
module MovedAdminForm
  private

  def refuse_moved_form(path)
    flash[:error] = _('That page was out of date, so nothing was changed. ' \
                      'Check this page, then try again from here.')
    redirect_to path, status: :see_other
  end
end
