require 'spec_helper'

RSpec.describe 'External release search and safety page' do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include_context 'with document OCR off'

  let(:admin) { FactoryBot.create(:admin_user) }
  let(:owner) { FactoryBot.create(:user, trusted: true) }
  let(:root) { PublicBody.category_root }
  let(:places) do
    Category.create!(title: 'Place', description: '', parent_ids: [root.id])
  end
  let!(:south_east) do
    Category.create!(title: 'South East', description: '',
                     category_tag: 'south_east', parent_ids: [places.id])
  end
  let(:westmoor) do
    FactoryBot.create(:public_body,
                      name: 'Westmoor Borough Council',
                      tag_string: 'south_east')
  end
  let(:northshire) do
    FactoryBot.create(:public_body,
                      name: 'Northshire County Council',
                      tag_string: 'north_east')
  end

  def page
    Nokogiri::HTML(response.body)
  end

  def make_release(body, title, date, **attrs)
    AuthorityGroups::ExternalRelease.create!(
      public_body: body,
      title: title,
      url: "https://example.invalid/#{body.id}/#{title.parameterize}-#{date}",
      released_on: date,
      **attrs
    )
  end

  it 'opens the named authority’s documents from either log listing' do
    make_release(westmoor, 'Road repairs', Date.new(2026, 6, 1))
    ['/releases', '/documents', '/documents?kind=disclosure_log'].each do |path|
      get path
      href = page.at_css('.releases__authority')['href']
      expect(href).to eq("/body/#{westmoor.url_name}/documents")
      get href
      expect(response).to have_http_status(:ok)
      expect(page.css('#navigation [aria-current=true]').map(&:text)).
        to eq(['Authorities'])
      expect(page.at_css('.body-tabs [aria-current]').text).to eq('Documents')
      expect(page.at_css('.body-elsewhere').text).to include('Road repairs')
    end
  end

  it 'keeps the same filter values in the compact and sidebar controls' do
    make_release(westmoor, 'School transport', Date.new(2026, 4, 1))
    make_release(northshire, 'School contracts', Date.new(2025, 3, 1))
    ['/releases', '/documents', '/documents?kind=disclosure_log'].each do |path|
      get path, params: { q: 'school', year: '2026' }
      compact = page.at_css('.documents-filters-toggle form')
      sidebar = page.at_css('.documents__filters form')
      expect(compact.at_css('input[name="q"]')['value']).to eq('school')
      expect(compact.at_css('input[type="radio"]')).to be_nil
      expect(compact.at_css('label[for="filter-year"]').text).to eq('Year')
      expect(compact.at_css('#filter-year option[selected]')['value']).
        to eq('2026')
      compact.css('select').each do |select|
        radios = sidebar.css("input[name='#{select['name']}']")
        expect(select.css('option').map { _1['value'] }).
          to eq(radios.map { _1['value'] })
      end
    end
  end

  it 'explains the cut-off when the authority list is shortened' do
    stub_const('AuthorityGroups::ReleaseSearch::BODY_FACET_LIMIT', 1)
    make_release(westmoor, 'School transport', Date.new(2026, 4, 1))
    make_release(northshire, 'School contracts', Date.new(2025, 3, 1))
    get '/releases', params: { q: 'school' }
    expect(page.css('.documents-facet__hint a').map { _1['href'] }).
      to eq(['/groups', '/groups'])
    expect(page.at_css('#filter-body')['aria-describedby']).
      to eq('body-filter-hint-compact')

    get '/releases', params: { q: 'contracts' }
    expect(page.at_css('.documents-facet__hint')).to be_nil
    expect(page.at_css('#filter-body')['aria-describedby']).to be_nil
  end

  it 'lists visible releases newest first with report forms and stays indexable unfiltered' do
    older = make_release(westmoor, 'Cycle lanes budget', Date.new(2025, 5, 1))
    newer = make_release(northshire, 'Library opening hours',
                         Date.new(2026, 6, 1))
    make_release(westmoor, 'Hidden budget', Date.new(2026, 7, 1),
                 hidden_at: Time.current)

    get '/releases'
    expect(response).to have_http_status(:ok)
    expect(response.headers['x-robots-tag']).to be_nil
    expect(page.css('.releases__title').map { _1.text.squish }).
      to eq(['Library opening hours (another site)',
             'Cycle lanes budget (another site)'])
    expect(response.body).not_to include('Hidden budget')
    expect(page.css('a[href^="/report?release_id="]')).to be_empty
    forms = page.css('form.release-report-form[action="/report"]')
    expect(forms.map { _1.at_css('input[name="release_id"]')['value'] }).
      to eq([newer.id.to_s, older.id.to_s])
    expect(page.at_css('a[href="/releases/about"]')).to be_present
    expect(page.at_css('a[href="/report"]')['rel']).to eq('nofollow')
  end

  it 'searches by full text, highlights terms, sorts newest, filters by facet, and sets noindex' do
    make_release(westmoor, 'School transport contracts', Date.new(2026, 3, 1))
    make_release(northshire, 'School transport spending', Date.new(2025, 3, 1))
    make_release(westmoor, 'Pothole repairs', Date.new(2026, 4, 1))

    get '/releases', params: { q: 'school transport' }
    expect(response).to have_http_status(:ok)
    expect(response.headers['x-robots-tag']).to eq('noindex, nofollow')
    expect(page.css('.releases__title').map { _1.text.squish }).
      to eq(['School transport contracts (another site)',
             'School transport spending (another site)'])
    expect(page.css('.releases__title mark').map(&:text)).
      to include('School', 'transport')

    get '/releases', params: { q: 'school transport', sort: 'newest' }
    expect(page.at_css('.documents-sort strong').text).to eq('Newest')

    get '/releases', params: { q: 'school transport', group: 'south_east' }
    expect(page.css('.releases__title').map { _1.text.squish }).
      to eq(['School transport contracts (another site)'])
    expect(page.at_css('.documents__active').text).to include('South East')

    get '/releases', params: { q: 'school transport', year: '2025' }
    expect(page.css('.releases__title').map { _1.text.squish }).
      to eq(['School transport spending (another site)'])
  end

  it 'filters external releases directly into regular /documents search and Disclosure logs tab' do
    request = FactoryBot.create(:info_request, user: owner,
                                               public_body: westmoor)
    doc = delivered_document(request, 'parking.txt', 'text/plain',
                             "Parking permits policy\n",
                             kind: 'decision_letter')
    publish(doc, by: admin).update!(title: 'Parking permits decision')
    make_release(westmoor, 'Parking permits revenue', Date.new(2026, 2, 1))
    make_release(northshire, 'Parking permits north', Date.new(2025, 2, 1))

    get '/documents', params: { q: 'parking' }
    expect(response).to have_http_status(:ok)
    expect(page.at_css('.document-result__title').text).
      to include('Parking permits decision')
    expect(page.at_css('#documents-count').text.squish).
      to include('1 document shared here', '2 disclosure log releases')
    expect(page.at_css('#documents-count a')['href']).
      to eq('#documents-releases')
    expect(page.css('#documents-releases .releases__title').
             map { _1.text.squish }).
      to eq(['Parking permits revenue (another site)',
             'Parking permits north (another site)'])
    expect(page.css('.documents-kinds a').map(&:text)).
      to include('Disclosure logs')

    # Filtering by group narrows both published documents and disclosure logs.
    get '/documents', params: { q: 'parking', group: 'south_east' }
    expect(page.css('#documents-releases .releases__title').
             map { _1.text.squish }).
      to eq(['Parking permits revenue (another site)'])

    # Switching to Disclosure logs shows only external releases with facets.
    get '/documents',
        params: { kind: 'disclosure_log', q: 'parking', sort: 'newest' }
    expect(response).to have_http_status(:ok)
    expect(response.headers['x-robots-tag']).to eq('noindex, nofollow')
    expect(page.css('.document-result')).to be_empty
    expect(page.css('.releases__title').map { _1.text.squish }).
      to eq(['Parking permits revenue (another site)',
             'Parking permits north (another site)'])
    expect(page.at_css('.documents-sort strong').text).to eq('Newest')

    # Document-specific kind tabs keep external releases out.
    get '/documents', params: { kind: 'decision_letter', q: 'parking' }
    expect(page.at_css('#documents-releases')).to be_nil
    expect(page.css('.document-result').size).to eq(1)
  end

  it 'shows matching disclosure log releases on /documents even when no local document matches' do
    make_release(westmoor, 'Harbour dredging tender', Date.new(2026, 2, 1))

    get '/documents', params: { q: 'dredging' }
    expect(response).to have_http_status(:ok)
    expect(page.css('#documents-releases .releases__title').
             map { _1.text.squish }).
      to eq(['Harbour dredging tender (another site)'])
    expect(page.text).
      not_to include('No published documents match this search.')
    expect(page.at_css('#documents-count').text.squish).
      to eq('1 disclosure log release matching “dredging”')
  end

  it 'shows the scale of the disclosure logs before the list, even without a query' do
    make_release(westmoor, 'Harbour access', Date.new(2026, 2, 1))
    get '/documents'
    expect(page.at_css('#documents-count')['class'].split).
      not_to include('visually-hidden')
    expect(page.at_css('#documents-count').text.squish).
      to eq('1 disclosure log release')
  end

  it 'keeps the query and common filters when switching to all documents' do
    get '/releases', params: { q: 'parking', group: 'scotland', year: '2026',
                               body: westmoor.url_name, sort: 'newest' }
    url = URI(page.at_css('.page-band__figures a')['href'])
    expect(url.path).to eq('/documents')
    expect(Rack::Utils.parse_query(url.query)).
      to eq('q' => 'parking', 'body' => westmoor.url_name,
            'group' => 'scotland', 'year' => '2026')

    get url.to_s
    expect(page.at_css('.documents__active').text).to include(westmoor.name)
    expect(page.at_css('.documents__active').text).
      not_to include(westmoor.url_name)
  end

  it 'shows disclosure logs when the address also carries a document filter' do
    make_release(westmoor, 'Parking fines by ward', Date.new(2026, 5, 1))

    ['file_type=pdf', 'sector=health'].each do |extra|
      get "/documents?kind=disclosure_log&#{extra}"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Parking fines by ward')
    end
  end

  it 'publishes the search safety, ranking, reporting and appeals statement' do
    get '/releases/about'
    expect(response).to have_http_status(:ok)
    expect(page.at_css('#content h1').text).
      to eq('Search, safety and reporting')
    expect(page.at_css('a[href="/report"]')['rel']).to eq('nofollow')
    appeal = page.at_css('a[href="/report?reason=removal_appeal"]')
    expect(appeal['rel']).to eq('nofollow')
    expect(page.text).to include('How results are ordered')
    expect(page.text).to include('Reporting illegal, harmful or wrong content')
    expect(page.text).to include('Appealing a removal')
  end

  it 'explains how search protects children and links to the report form' do
    get '/releases/about'
    section = page.at_css('section[aria-labelledby="about-children"]')
    expect(section.at_css('h2#about-children').text).
      to eq('Protecting children in search')
    expect(section.text).to include(
      'selected disclosure logs', 'pornography',
      'suicide, self-harm or eating disorders', 'bullying',
      'Children, parents', 'without an account'
    )
    expect(section.at_css('a[rel="nofollow"]')['href']).
      to eq(new_content_report_path)
    expect(page.at_css('#about-reporting').parent.text).
      to include('harmful to children first')
  end

  it 'lets group release pages search within the group' do
    make_release(westmoor, 'Parking permits', Date.new(2026, 2, 1))

    get '/groups/south_east/releases'
    form = page.at_css('form.body-search')
    expect(form['action']).to eq('/releases')
    expect(form.at_css('input[name="group"]')['value']).to eq('south_east')
  end

  it 'shows date provenance and a reason without listing other keywords' do
    day = Date.new(2026, 3, 1)
    hidden = make_release(westmoor, 'Hidden record', day,
                          keywords: 'grants', hidden_at: Time.current)
    entry = make_release(westmoor, 'Council budget', day,
                         keywords: 'grants unseenmarker',
                         date_source: 'received')
    make_release(northshire, 'Grants', day, date_source: 'published')
    make_release(northshire, 'Grants review', day)
    %w[/search /releases /documents].each do |path|
      get path, params: { q: 'grants' }
      expect(response).to have_http_status(:ok)
      expect(response.headers['Cache-Control']).to eq('private, no-store')
      expect(response.body).not_to include('unseenmarker', hidden.url)
      expect(page.css('time.release-date[datetime="2026-03-01"]').size).to eq(3)
      expect(page.text).to include('Request received 1 Mar 2026',
                                   'Published 1 Mar 2026',
                                   'Log date 1 Mar 2026')
      expect(page.text.scan('Keyword match').size).to eq(1)
      expect(page.at_css("a[href='#{entry.url}']")['rel'].split).
        to include('noreferrer')
    end
    entry.hide!
    get '/documents', params: { kind: 'disclosure_log', q: 'grants' }
    expect(response.body).not_to include(entry.url, 'Keyword match')
    get '/documents.json', params: { q: 'grants' }
    expect(response.parsed_body).to be_empty
  end

  it 'shows a visible warning when browsing logs times out' do
    allow(AuthorityGroups::ExternalRelease).to receive(:transaction).
      and_raise(ActiveRecord::QueryCanceled)
    get '/releases'
    heading = page.at_css('#releases-count')
    expect(heading.text).to include('Disclosure log search took too long')
    expect(heading['class']).not_to include('visually-hidden')
    expect(page.text).not_to include('No disclosure log releases listed')
  end

  it 'explains incomplete external results in both combined searches' do
    allow(AuthorityGroups::ExternalRelease).to receive(:transaction).
      and_raise(ActiveRecord::QueryCanceled)
    %w[/search /documents].each do |path|
      get path, params: { q: 'zebracorn' }
      expect(page.text).to include('Disclosure log search took too long')
      expect(page.text).not_to include('Nothing matches',
                                       'No published documents match')
    end
    expect(AuthorityGroups::ExternalRelease).to have_received(:transaction).
      twice
  end
end
