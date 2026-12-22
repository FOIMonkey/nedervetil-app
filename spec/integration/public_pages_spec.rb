require 'spec_helper'

RSpec.describe 'Public pages', type: :request do
  it 'describes the public home page once without copying query text' do
    get '/', params: { q: 'example-unused-text' }
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML5(response.body)
    expect(page.at_css('meta[property="og:type"]')['content']).to eq('website')
    expect(page.at_css('meta[property="og:url"]')['content']).
      not_to include('example-unused-text')
    description = page.css('meta[name="description"]').pluck('content')
    expect(description.length).to eq(1)
    expect(description.first).to include('public bodies')
    expect(description.first).not_to include('example-unused-text')
    expect(page.css('meta[property="og:description"]').pluck('content')).
      to eq(description)
  end

  %w[400 404 406-unsupported-browser 422 500].each do |name|
    it "offers a way back when serving the static #{name} page" do
      file = Rails.public_path.join("#{name}.html")
      page = Nokogiri::HTML5(file.read)
      expect(page.at_css('html')['lang']).to eq('en')
      expect(page.at_css('meta[name="robots"]')['content']).
        to include('noindex')
      expect(page.css('main h1').size).to eq(1)
      expect(page.css('main a').size).to eq(1)
      expect(%w[/ /search /help]).to include(page.at_css('main a')['href'])
      expect(page.css('script, link, img, iframe, form')).to be_empty
    end
  end
end
