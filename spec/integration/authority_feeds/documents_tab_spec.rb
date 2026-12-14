require 'spec_helper'

RSpec.describe 'An authority’s Documents tab' do
  include PublicationFeedHelpers
  include_context 'with document OCR off'
  include_context 'with production error pages'

  def releases_shown
    Nokogiri::HTML(response.body).css('.body-elsewhere .group-page__external').
      map do |link|
        link.text.squish.delete_suffix(' (another site)')
      end
  end

  it 'marks only links that needed a keyword and hides the term list' do
    make_feed_document
    ['Annual report', 'Bridge repairs'].each_with_index do |title, i|
      AuthorityGroups::ExternalRelease.create!(
        public_body: @feed_authority, title: title,
        keywords: 'bridges unusedterm',
        url: "https://log.example.invalid/item-#{i}", released_on: Date.current
      )
    end
    get "/body/#{@feed_authority.url_name}/documents", params: { q: 'bridges' }
    html = Nokogiri::HTML(response.body)
    marked = html.css('.body-elsewhere li').select do |item|
      item.text.include?('Keyword match')
    end
    expect(marked.sole.text).to include('Annual report')
    expect(response.body).not_to include('unusedterm')
  end

  it 'pages releases apart from documents, so every release can be reached' do
    make_feed_document
    body = @feed_authority
    titles = (1..25).map do |n|
      AuthorityGroups::ExternalRelease.create!(
        public_body: body, title: format('Release %02d', n),
        released_on: Date.new(2026, 1, 1) + n,
        url: "https://log.example.invalid/release-#{n}"
      ).title
    end.reverse
    walk = ->(params) do
      (1..4).flat_map do |n|
        get "/body/#{body.url_name}/documents",
            params: params.merge(releases_page: n)
        expect(response).to have_http_status(:ok)
        releases_shown
      end
    end

    expect(walk.call({})).to eq(titles)
    get "/body/#{body.url_name}/documents"
    expect(releases_shown.size).to eq(10)
    expect(Nokogiri::HTML(response.body).css('.groups-pager a[rel="next"]').
             map { |link| link['href'] }).
      to eq(["/body/#{body.url_name}/documents?releases_page=2"])
    expect(walk.call(q: 'Release')).to eq(titles)
    get "/body/#{body.url_name}/documents",
        params: { host: 'evil.example', releases_page: 2 }
    expect(Nokogiri::HTML(response.body).css('.groups-pager a').
             map { |link| link['href'] }).to all(start_with('/body/'))
  end

  it 'follows Next for keyword-only matches and preserves the query' do
    make_feed_document
    titles = (1..21).map do |n|
      AuthorityGroups::ExternalRelease.create!(
        public_body: @feed_authority, title: "Report #{n}",
        keywords: 'bridges unusedterm',
        url: "https://log.example.invalid/bridges-#{n}",
        released_on: Date.new(2026, 1, n)
      ).title
    end.reverse
    AuthorityGroups::ExternalRelease.create!(
      public_body: @feed_authority, title: 'Unrelated report',
      url: 'https://log.example.invalid/other', released_on: Date.current
    )

    path = "/body/#{@feed_authority.url_name}/documents"
    get path, params: { q: 'bridges' }
    expect(releases_shown).to eq(titles.first(20))
    html = Nokogiri::HTML(response.body)
    next_link = html.at_css('.groups-pager a[rel="next"]')
    expect(next_link.text).to eq('Next')
    expect(next_link['href']).to eq("#{path}?q=bridges&releases_page=2")

    get next_link['href']
    expect(releases_shown).to eq(titles.last(1))
    html = Nokogiri::HTML(response.body)
    expect(html.at_css('.body-elsewhere li').text).to include('Keyword match')
    expect(response.body).not_to include('unusedterm')
    expect(html.at_css('.groups-pager a[rel="next"]')).to be_nil
    get html.at_css('.groups-pager a[rel="prev"]')['href']
    expect(releases_shown).to eq(titles.first(20))
  end
end
