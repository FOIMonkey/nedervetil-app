require 'spec_helper'

RSpec.describe AuthorityGroups::ReleaseSearch do
  let(:root) { PublicBody.category_root }
  let(:places) do
    Category.create!(title: 'Place', description: '', parent_ids: [root.id])
  end
  let(:types) do
    Category.create!(title: 'Type', description: '', parent_ids: [root.id])
  end
  let!(:yorkshire) do
    Category.create!(title: 'Yorkshire', description: '',
                     category_tag: 'yorkshire', parent_ids: [places.id])
  end
  let!(:councils) do
    Category.create!(title: 'Councils', description: '',
                     category_tag: 'local_council', parent_ids: [types.id])
  end
  let(:york) do
    FactoryBot.create(:public_body,
                      name: 'Yorkshire Borough Council',
                      tag_string: 'yorkshire local_council')
  end
  let(:glasgow) do
    FactoryBot.create(:public_body,
                      name: 'Clyde City Council',
                      tag_string: 'local_council scotland')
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

  it 'matches by full-text search with English stemming and excludes hidden rows' do
    matched = make_release(york, 'Parking fines by ward', Date.new(2026, 4, 1))
    make_release(york, 'Hidden parking fines', Date.new(2026, 5, 1),
                 hidden_at: Time.current)
    make_release(york, 'School catering contracts', Date.new(2026, 4, 2))

    search = described_class.new(q: 'parked fine')
    expect(search.query?).to be(true)
    expect(search.filtered?).to be(true)
    expect(search.total).to eq(1)
    expect(search.results).to eq([matched])
  end

  it 'matches via behind-the-scenes keywords and ranks title matches ahead of keyword matches' do
    keyword_only = make_release(
      york,
      'PCN Statistics',
      Date.new(2026, 9, 1),
      keywords: 'parking penalty fines unpaid cancelled'
    )
    title_match = make_release(
      york,
      'Parking fines issued',
      Date.new(2025, 1, 1)
    )

    search = described_class.new(q: 'parking fines')
    expect(search.total).to eq(2)
    expect(search.results).to eq([title_match, keyword_only])
    expect(search.highlighted_title(keyword_only)).to eq('PCN Statistics')
    expect(search.highlighted_title(keyword_only)).not_to include('unpaid')
  end

  it 'ranks stronger title matches first and breaks ties newest first' do
    weaker = make_release(
      york,
      'Annual spending report including minor gritting note',
      Date.new(2026, 9, 1)
    )
    older_strong = make_release(york, 'Gritting gritting routes',
                                Date.new(2025, 1, 1))
    newer_strong = make_release(york, 'Gritting gritting routes 2026',
                                Date.new(2026, 1, 1))

    search = described_class.new(q: 'gritting')
    expect(search.results).to eq([newer_strong, older_strong, weaker])

    newest = described_class.new(q: 'gritting', sort: 'newest')
    expect(newest.results).to eq([weaker, newer_strong, older_strong])
    expect(newest.params_with(:year, '2026')).
      to eq(q: 'gritting', sort: 'newest', year: '2026')
    expect(newest.params_with(:q, nil)).to eq({})
  end

  it 'highlights matched query words safely with HTML escaping' do
    release = make_release(
      york, 'Parking <script>alert(1)</script> & fines', Date.new(2026, 4, 1)
    )
    search = described_class.new(q: 'parked')
    title = search.highlighted_title(release)
    expect(title).to be_html_safe
    expect(title).to include('<mark>Parking</mark>')
    expect(title).to include('&amp; fines')
    expect(title).not_to include('<script>')
  end

  it 'filters by group, nation, authority, and year and computes accurate facets' do
    r1 = make_release(york, 'Bin collections 2026', Date.new(2026, 3, 10))
    r2 = make_release(york, 'Bin collections 2025', Date.new(2025, 3, 10))
    r3 = make_release(glasgow, 'Bin collections Scotland', Date.new(2026, 6, 1))
    make_release(york, 'Bin collections hidden', Date.new(2026, 7, 1),
                 hidden_at: Time.current)

    all = described_class.new(q: 'bin')
    expect(all.total).to eq(3)
    expect(all.facet(:body)).
      to eq([[york.url_name, york.name, 2],
             [glasgow.url_name, glasgow.name, 1]])
    expect(all.facet(:group)).
      to eq([['local_council', 'Councils', 3],
             ['yorkshire', 'Yorkshire', 2]])
    expect(all.facet(:year)).to eq([['2026', '2026', 2], ['2025', '2025', 1]])

    by_group = described_class.new(q: 'bin', group: 'yorkshire')
    expect(by_group.results).to contain_exactly(r1, r2)
    expect(by_group.label_for(:group, 'yorkshire')).to eq('Yorkshire')

    by_nation = described_class.new(q: 'bin', group: 'scotland')
    expect(by_nation.results).to eq([r3])
    expect(by_nation.label_for(:group, 'scotland')).to eq('Scotland')

    by_year = described_class.new(q: 'bin', year: '2025')
    expect(by_year.results).to eq([r2])

    by_body = described_class.new(q: 'bin', body: glasgow.url_name)
    expect(by_body.results).to eq([r3])
    expect(by_body.label_for(:body, glasgow.url_name)).to eq(glasgow.name)
  end

  it 'ignores invalid filter values and returns zero for unknown authorities' do
    make_release(york, 'Bridge repairs', Date.new(2026, 2, 1))

    bad_filters = described_class.new(year: '1800', group: 'nonexistent')
    expect(bad_filters.filters).to eq({})
    expect(bad_filters.total).to eq(1)

    unknown_body = described_class.new(body: 'no_such_authority')
    expect(unknown_body.total).to eq(0)
    expect(unknown_body.results).to eq([])
  end

  it 'paginates cleanly and builds filter params' do
    5.times do |index|
      make_release(york, "Road works #{index}", Date.new(2026, 1, index + 1))
    end

    page1 = described_class.new({ q: 'road', page: 1 }, 2)
    page2 = described_class.new({ q: 'road', page: 2 }, 2)
    expect(page1.pages).to eq(3)
    expect(page1.results.size).to eq(2)
    expect(page2.results.size).to eq(2)
    expect(page1.results.map(&:id) & page2.results.map(&:id)).to eq([])
    expect(page1.params_with(:year, '2026')).to eq(q: 'road', year: '2026')
    expect(page1.params_with(:q, nil)).to eq({})
  end

  it 'keeps unfiltered facet labels locale-specific and reflects hidden groups across a warm cache' do
    store = ActiveSupport::Cache::MemoryStore.new
    allow(Rails).to receive(:cache).and_return(store)
    en_url_name = york.url_name
    AlaveteliLocalization.with_locale(:es) do
      york.update!(name: 'Consejo de Yorkshire', short_name: '')
      yorkshire.update!(title: 'Condado de Yorkshire', description: '')
    end
    make_release(york, 'Bridge maintenance schedule', Date.new(2026, 4, 1))

    AlaveteliLocalization.with_locale(:es) do
      warmed = described_class.new({})
      expect(warmed.facet(:body)).
        to eq([['consejo_de_yorkshire', 'Consejo de Yorkshire', 1]])
      expect(warmed.facet(:group)).
        to include(['yorkshire', 'Condado de Yorkshire', 1])
    end

    en_search = described_class.new({})
    expect(en_search.total).to eq(1)
    expect(en_search.facet(:body)).
      to eq([[en_url_name, 'Yorkshire Borough Council', 1]])
    expect(en_search.facet(:group)).
      to eq([['local_council', 'Councils', 1], ['yorkshire', 'Yorkshire', 1]])

    AuthorityGroups::Setting.hide!(yorkshire)
    expect(described_class.new({}).facet(:group)).
      to eq([['local_council', 'Councils', 1]])
  end

  it 'marks the search too broad when PostgreSQL cancels a slow query' do
    make_release(york, 'Parking permits', Date.new(2026, 4, 1))
    search = described_class.new(q: 'parking')
    allow(AuthorityGroups::ExternalRelease).to receive(:transaction).
      and_raise(ActiveRecord::QueryCanceled, 'statement timeout')

    expect(search.too_broad?).to be(true)
    expect(search.total).to eq(0)
    expect(search.results).to eq([])
  end
end
