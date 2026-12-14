require 'spec_helper'

RSpec.describe 'Whole-site search' do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include_context 'with document OCR off'

  let(:admin) { FactoryBot.create(:admin_user) }
  let(:owner) do
    FactoryBot.create(:user, name: 'Rowan Requester', trusted: true)
  end

  after { HelpSite.reset_root! }

  def page
    Nokogiri::HTML(response.body)
  end

  def group(kind)
    page.at_css("#found-#{kind}")
  end

  def titles(kind)
    group(kind).css('.site-search__title, .document-result__title a').
      map { _1.text.squish }
  end

  def see_all(kind)
    link = group(kind).at_css('.site-search__all a')
    link && [link.text.squish, link['href']]
  end

  def published(title, text, request: FactoryBot.create(:info_request, user: owner))
    document = delivered_document(request, 'records.txt', 'text/plain', text)
    publish(document, by: admin).tap { _1.update!(title: title) }
  end

  it 'shows the box and what it searches, and is indexed, before any words are typed' do
    get '/search'
    expect(response).to have_http_status(:ok)
    expect(page.at_css('#content h1').text).to eq('Search')
    expect(page.at_css('form.site-search__form')['action']).to eq('/search')
    expect(page.at_css('.site-search__intro')).to be_present
    expect(page.at_css('.site-search__group')).to be_nil
    expect(response.headers['x-robots-tag']).to be_nil
  end

  it 'lists up to four authorities, with all of them on the A to Z list' do
    bodies = Array.new(5) do |n|
      FactoryBot.create(:public_body, name: "Quorbish #{n} District Council")
    end
    get '/search', params: { q: 'quorbish' }
    expect(page.at_css('#content h1').text).to eq('Search results')
    expect(response.headers['x-robots-tag']).to eq('noindex, nofollow')
    expect(titles(:authorities)).to eq(bodies.first(4).map(&:name))
    expect(see_all(:authorities)).to eq(
      ['See all 5 authorities',
       '/body/list/all?public_body_query=quorbish']
    )

    get see_all(:authorities).last
    expect(response.body).to include(bodies.last.name)
  end

  # "Burglaries" is only in one of the Policing topic's questions, and
  # "which" is nowhere in that topic.
  it 'finds topics by their questions too, leaving out words like "which"' do
    get '/search', params: { q: 'which burglaries' }
    expect(titles(:topics)).to eq(['Policing'])
    expect(group(:topics).at_css('a')['href']).to eq('/topics/policing')
    expect(see_all(:topics)).to be_nil

    get '/search', params: { q: 'council' }
    expect(titles(:topics).size).to eq(SiteSearch::SHOWN)
    expect(see_all(:topics)).to eq(['See all topics', '/topics'])
  end

  # "People" singular is "person", which the Homes question doesn't have.
  it 'finds topics by the words as typed, leaving out words under three letters' do
    get '/search', params: { q: 'homeless people' }
    expect(titles(:topics)).to eq(['Homes'])

    get '/search', params: { q: 'my council tax' }
    expect(titles(:topics)).to eq(['Tax and benefits'])
  end

  # The Homes topic asks about "people", and no topic says "person".
  it 'finds topics by the plural of a word typed in the singular' do
    get '/search', params: { q: 'person' }
    expect(titles(:topics)).to eq(['Homes'])
  end

  # These words are only in the questions' keywords, which the request form
  # matches letters against.
  it "finds topics by their questions' keywords" do
    get '/search', params: { q: 'rough sleeping' }
    expect(titles(:topics)).to eq(['Homes'])

    get '/search', params: { q: 'storm overflow' }
    expect(titles(:topics)).to eq(['Rivers and coasts'])
  end

  # Health services has "agency" in its summary; Streets and bins, listed
  # first, only in an authority's name.
  it 'puts topics with every word in the title or summary first' do
    get '/search', params: { q: 'agency' }
    expect(titles(:topics).first(2)).
      to eq(['Health services', 'Streets and bins'])
  end

  it 'finds help answers as the help page filters them, and has no help group without a pack' do
    get '/search', params: { q: 'loan' }
    expect(group(:help)).to be_nil

    HelpSite.root = Rails.root.join('spec/fixtures/help_site').to_s
    get '/search', params: { q: 'loan' }
    expect(titles(:help)).
      to eq(['How long can I keep a book?', 'Can I renew a loan?'])
    expect(group(:help).at_css('a')['href']).to eq('/help/borrowing/how-long')
    expect(group(:help).css('.site-search__from').map(&:text).uniq).
      to eq(['Borrowing books'])
    expect(see_all(:help)).to be_nil

    get '/help', params: { q: 'loan' }
    expect(page.at_css('#help-find')['value']).to eq('loan')
    expect(response.headers['x-robots-tag']).to eq('noindex, nofollow')
    get '/help'
    expect(response.headers['x-robots-tag']).to be_nil
  end

  it 'reads no help pack before any words are typed' do
    HelpSite.root = Rails.root.join('spec/fixtures/help_site').to_s
    expect(HelpSite).not_to receive(:content)
    get '/search'
    expect(response).to have_http_status(:ok)
  end

  it 'still shows the other groups when the help pack has a mistake' do
    Dir.mktmpdir do |root|
      File.write(File.join(root, 'sections.yml'), "sections: [unclosed\n")
      HelpSite.root = root
      get '/search', params: { q: 'potholes' }
      expect(response).to have_http_status(:ok)
      expect(group(:help)).to be_nil
      expect(titles(:topics)).to eq(['Streets and bins'])
    end
  end

  it 'loads only the documents it shows, and counts the rest' do
    Array.new(SiteSearch::SHOWN_DOCUMENTS + 1) do |n|
      published("Zebracorn routes #{n}", "Zebracorn depot routes\n")
    end
    expect(SiteSearch.new('zebracorn').documents_search.results.size).
      to eq(SiteSearch::SHOWN_DOCUMENTS)

    get '/search', params: { q: 'zebracorn' }
    expect(titles(:documents).size).to eq(SiteSearch::SHOWN_DOCUMENTS)
    expect(see_all(:documents)).to eq(
      ["See all #{SiteSearch::SHOWN_DOCUMENTS + 1} documents",
       '/documents?q=zebracorn']
    )
  end

  it 'lists published documents with their page lines, never drafts' do
    document = published('Winter gritting routes', "Zebracorn depot routes\n")
    draft = delivered_document(
      FactoryBot.create(:info_request, user: owner), 'draft.txt', 'text/plain',
      "Zebracorn in a draft\n"
    )
    draft.update!(title: 'Zebracorn draft')

    get '/search', params: { q: 'zebracorn' }
    expect(titles(:documents)).to eq(['Winter gritting routes'])
    expect(group(:documents).at_css('.document-result__snippet').text).
      to include('Zebracorn')
    expect(group(:documents).at_css('.document-result__title a')['href']).
      to eq("/documents/#{document.to_param}")
    expect(see_all(:documents)).to be_nil
  end

  it 'never shows requests or people, whatever their words' do
    person = FactoryBot.create(:user, name: 'Zebracorn Person')
    FactoryBot.create(:info_request, user: person, title: 'Zebracorn routes')
    get '/search', params: { q: 'zebracorn' }
    expect(page.at_css('.site-search__none h2').text).
      to eq('Nothing matches “zebracorn”')
    expect(page.css('#content a').map { _1['href'] }).
      not_to include(match(%r{\A/(request|user)/}))
    expect(response.body).not_to include('Zebracorn Person', 'Zebracorn routes')
  end

  it 'links to each group from the top when more than one kind matches' do
    FactoryBot.create(:public_body, name: 'Potholes Repair Agency')
    get '/search', params: { q: 'potholes' }
    jump = page.css('.site-search__jump a')
    expect(jump.map { [_1.text.squish, _1['href']] }).
      to eq([['Authorities (1)', '#found-authorities'],
             ['Topics (1)', '#found-topics']])

    get '/search', params: { q: 'how many potholes' }
    expect(page.at_css('.site-search__jump')).to be_nil
  end

  it 'lists visible disclosure log releases, never hidden ones, with report links and a see-all link' do
    body = FactoryBot.create(:public_body, name: 'Fenshire County Council')
    releases = Array.new(SiteSearch::SHOWN_RELEASES + 1) do |n|
      AuthorityGroups::ExternalRelease.create!(
        public_body: body,
        title: "Narwhal crossing scheme #{n}",
        url: "https://fenshire.example.invalid/foi/#{n}",
        released_on: Date.new(2026, 5, n + 1)
      )
    end
    AuthorityGroups::ExternalRelease.create!(
      public_body: body,
      title: 'Narwhal crossing hidden',
      url: 'https://fenshire.example.invalid/foi/hidden',
      released_on: Date.new(2026, 6, 1),
      hidden_at: Time.current
    )

    get '/search', params: { q: 'narwhal' }
    expect(titles(:releases).size).to eq(SiteSearch::SHOWN_RELEASES)
    expect(group(:releases).text).not_to include('Narwhal crossing hidden')
    expect(group(:releases).css('a[href^="/report?"]')).to be_empty
    forms = group(:releases).css('form.release-report-form')
    expect(forms.size).to eq(SiteSearch::SHOWN_RELEASES)
    expect(forms.first.at_css('input[name="release_id"]')['value']).
      to eq(releases.last.id.to_s)
    expect(group(:releases).at_css('.site-search__title mark').text).
      to eq('Narwhal')
    expect(see_all(:releases)).to eq(
      ["See all #{SiteSearch::SHOWN_RELEASES + 1} releases",
       '/releases?q=narwhal']
    )
  end

  it 'searches everything from the home page box' do
    get '/'
    form = page.at_css('#topics-q').ancestors('form').first
    expect(form['action']).to eq('/search')
    expect(page.at_css('#topics-q')['name']).to eq('q')
  end

  it 'offers related topics separately on a miss without retrying search' do
    expect(Disclosures::Search).to receive(:new).once.and_call_original
    get '/search', params: { q: 'missed bin collections' }

    expect(group(:topics)).to be_nil
    expect(page.at_css('.site-search__none a')['href']).to eq('/topics/streets')
    expect(page.css('.site-search__none .site-search__title').size).to be <= 2
  end

  it 'has a useful example even with an empty catalogue' do
    get '/'
    get '/search', params: { q: page.at_css('#topics-q')['placeholder'] }
    expect(group(:topics)).to be_present
  end

  it 'distinguishes an interrupted search from an empty one' do
    expect(Disclosures::SearchEntry).to receive(:transaction).once.
      and_raise(ActiveRecord::QueryCanceled)
    get '/search', params: { q: 'zebracorn' }

    expect(page.at_css('.site-search [role=status]').text).
      to include('too long')
    expect(page.text).not_to include('Nothing matches')
  end

  it 'keeps other groups when the document query is cancelled' do
    allow(Disclosures::SearchEntry).to receive(:transaction).
      and_raise(ActiveRecord::QueryCanceled)
    get '/search', params: { q: 'potholes' }

    expect(group(:topics)).to be_present
    expect(group(:documents)).to be_nil
    expect(page.at_css('.site-search [role=status]')).to be_present
  end

  it 'omits an empty group when the count alone finished' do
    published('Bridge ledger', 'Bridge ledger')
    allow(Disclosures::SearchEntry).to receive(:transaction).and_call_original
    expect(Disclosures::SearchEntry).to receive(:transaction).ordered.
      and_call_original
    expect(Disclosures::SearchEntry).to receive(:transaction).ordered.
      and_raise(ActiveRecord::QueryCanceled)
    get '/search', params: { q: 'ledger' }

    expect(group(:documents)).to be_nil
    expect(page.at_css('.site-search [role=status]')).to be_present
    expect(page.text).not_to include('Nothing matches')
  end
end
