# Serves robots.txt and sitemaps using the configured DOMAIN, not request host.
class CrawlersController < ApplicationController
  skip_before_action :html_response

  def robots
    render formats: [:text], content_type: 'text/plain', layout: false
  end

  # Serves the sitemap index or a numbered sitemap written by sitemap:generate.
  def sitemap
    file = PublicSitemap.file(params[:number])
    return head :not_found unless file.exist?

    render body: file.read, content_type: 'application/xml'
  end
end
