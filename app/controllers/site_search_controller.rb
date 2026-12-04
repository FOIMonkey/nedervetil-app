# Public search at /search across authorities, topics, help, and documents.
class SiteSearchController < ApplicationController
  before_action { HelpSite.reload_in_development! }

  def index
    # Redirect legacy ?query= links to ?q=.
    if params[:q].blank? && params[:query].present?
      return redirect_to site_search_path(q: params[:query].to_s),
                         status: :moved_permanently
    end

    @search = SiteSearch.new(params[:q])
    set_no_crawl_headers if @search.query?
    @title = @search.query? ? _('Search results') : _('Search')
  end
end
