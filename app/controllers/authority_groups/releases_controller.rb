module AuthorityGroups
  # Public search across visible external disclosure-log releases and the
  # search safety / reporting statement.
  class ReleasesController < ::ApplicationController
    def index
      @search = ReleaseSearch.new(
        params.except(:request_choice).
          permit(:q, :page, :sort, *ReleaseSearch::FILTERS)
      )
      if @search.filtered? || @search.page > 1 || params[:sort].present?
        set_no_crawl_headers
      end
      @title = if @search.query?
                 _('Disclosure log search results')
               else
                 _('Disclosure log releases')
               end
    end

    def about
      @title = _('Search, safety and reporting')
    end
  end
end
