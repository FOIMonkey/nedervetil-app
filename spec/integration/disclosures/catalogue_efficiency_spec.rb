require 'spec_helper'

RSpec.describe 'Catalogue query efficiency' do
  include PublicationFeedHelpers
  include_context 'with document OCR off'
  include_context 'with production error pages'

  let!(:document) { make_feed_document }
  let(:row) { Struct.new(:slug, :title, :search) }
  let(:topics) do
    [row.new('ledger', 'Ledger', 'ledger'),
     row.new('repairs', 'Repairs', 'repairs OR ward'),
     row.new('missing', 'Missing', 'quokkaword'),
     row.new('phrase', 'Phrase', '"ledger repairs" -snow')]
  end

  def topic_counts(params = {})
    Disclosures::TopicMatch.rebuild
    Disclosures::Search.new(params).facet(:topic).
      to_h { |slug, _, count| [slug, count] }
  end

  def selects
    queries = []
    listener = ->(*, payload) do
      unless payload[:cached] || %w[SCHEMA TRANSACTION].include?(payload[:name])
        queries << payload[:sql]
      end
    end
    ActiveRecord::Base.uncached do
      ActiveSupport::Notifications.subscribed(listener, 'sql.active_record') do
        yield
      end
    end
    queries.grep(/\A\s*(SELECT|WITH)\b/i)
  end

  def spread_over_bodies(base, count)
    bodies = Array.new(count) do |index|
      FactoryBot.create(:public_body, name: "Synthetic body #{count}-#{index}")
    end
    Disclosures::Document.where('id > ?', base).
      order(:id).each_with_index do |record, index|
        record.update_columns(public_body_id: bodies[index % count].id)
      end
    bodies
  end

  it 'batches overlapping metadata/page matches, counting a document once across matching pages' do
    allow(Topics::Topic).to receive(:all).and_return(topics)
    page = document.pages.first
    document.pages.create!(number: 2,
                           label: 'Page 2',
                           kind: page.kind,
                           text: page.text,
                           text_source: page.text_source)
    expect(topic_counts).to eq('ledger' => 1, 'repairs' => 1, 'phrase' => 1)
    expect(topic_counts(body: @feed_authority.url_name)).
      to eq('ledger' => 1, 'repairs' => 1, 'phrase' => 1)
    expect(selects { topic_counts }.size).to eq(1)
  end

  it 'drops only the topic facet’s own filter and retains every other filter' do
    allow(Topics::Topic).to receive(:all).and_return(topics)
    expect(topic_counts(topic: 'missing')).
      to eq('ledger' => 1, 'repairs' => 1, 'phrase' => 1)
    expect(topic_counts(q: 'quokkaword')).to eq({})
    expect(topic_counts(kind: 'decision_letter')).to eq({})
    expect(topic_counts(file_type: 'pdf')).to eq({})
    expect(topic_counts(year: '2024')).to eq({})
    expect(topic_counts(body: @feed_authority.url_name)).
      to eq('ledger' => 1, 'repairs' => 1, 'phrase' => 1)
    expect(topic_counts(body: 'no-such-authority')).to eq({})
  end

  it 'keeps unpublished drafts and callback-skipping restrictions out of topic counts' do
    allow(Topics::Topic).to receive(:all).and_return(topics)
    message = AttachmentFixtures.deliver(
      @feed_source, [['draft.txt', 'text/plain', "quokkaword\n"]]
    )
    draft = Disclosures::Creation.new(
      user: @feed_owner,
      attachment: message.get_attachments_for_display.first,
      kind: 'released_records'
    ).create!
    draft.update!(title: 'Private quokkaword',
                  description: 'Private quokkaword')
    expect(topic_counts).to eq('ledger' => 1, 'repairs' => 1, 'phrase' => 1)
    FoiAttachment.where(id: document.foi_attachment_id).
      update_all(prominence: 'hidden')
    expect(topic_counts).to eq({})
    expect(Disclosures::Search.new({}).total).to eq(0)
  end

  describe 'ranking' do
    # Details never match and the oldest document's page matches best, so only
    # ranking by its text puts it first. Newest is base + 4.
    def found
      search = Disclosures::Search.new(q: 'quokkaword')
      [search.total, search.results.map(&:id)]
    end

    let!(:base) do
      expand_catalogue(document, 4).tap do |first|
        Disclosures::Page.where('document_id > ?', first).
          update_all(text: 'quokkaword and much else besides, and more')
        Disclosures::Page.where(document_id: first + 1).
          update_all(text: 'quokkaword quokkaword quokkaword')
      end
    end

    it 'ranks by the whole text when the matches are within the limit' do
      expect(found).to eq([4, [base + 1, base + 4, base + 3, base + 2]])
    end

    it 'ranks by title and description above the limit, then newest, still listing every match once' do
      stub_const('Disclosures::Search::FULL_RANK_LIMIT', 2)
      expect(found).to eq([4, [base + 4, base + 3, base + 2, base + 1]])
    end

    it 'puts strong details ahead of newer documents above the limit' do
      stub_const('Disclosures::Search::FULL_RANK_LIMIT', 1)
      Disclosures::Document.where(id: base + 2).
        update_all(title: 'quokkaword')
      expect(found.last.first).to eq(base + 2)
    end

    it 'keeps the order across pages' do
      stub_const('Disclosures::Search::FULL_RANK_LIMIT', 2)
      stub_const('Disclosures::Search::PER_PAGE', 3)
      pages = [1, 2].flat_map do |number|
        Disclosures::Search.new(q: 'quokkaword', page: number).results.map(&:id)
      end
      expect(pages).to eq([base + 4, base + 3, base + 2, base + 1])
    end
  end

  it 'reuses matching totals without replacing a selected type’s narrower count' do
    search = Disclosures::Search.new({})
    expect(search.facet(:kind)).
      to eq([['released_records', 'Released records', 1]])
    expect(selects { expect(search.total).to eq(1) }).to be_empty
    filtered = Disclosures::Search.new(kind: 'decision_letter')
    expect(filtered.facet(:kind).sum { |_, _, count| count }).to eq(1)
    expect(filtered.total).to eq(0)
    document.update_columns(state: 'withdrawn')
    expect(Disclosures::Search.new({}).total).to eq(0)
  end

  it 'batches authority translations without changing labels or counts' do
    bodies = spread_over_bodies(expand_catalogue(document, 24), 8)
    search = Disclosures::Search.new({})
    values = nil
    expect(selects { values = search.facet(:body) }.size).to eq(3)
    expect(values.sum { |_, _, count| count }).to eq(25)
    bodies.each do |body|
      expect(values.to_h { |slug, _, count| [slug, count] }[body.url_name]).
        to eq(3)
    end
  end

  it 'never matches a draft, withdrawn or hidden-file document, filtered or not' do
    base = expand_catalogue(document, 3)
    marked = ->(id, text) do
      Disclosures::Document.find(id).pages.update_all(text: text)
    end
    marked.call(base + 1, 'Quokkalive tables')
    marked.call(base + 2, 'Quokkawithdrawn tables')
    marked.call(base + 3, 'Quokkahidden tables')
    Disclosures::Document.where(id: base + 2).update_all(state: 'withdrawn')
    Disclosures::Document.find(base + 3).foi_attachment.
      update_columns(prominence: 'hidden')
    document.pages.update_all(text: 'Quokkacurrent tables')
    expect(Disclosures::Document.listed.count).to eq(2)

    body = @feed_authority.url_name
    found = ->(word) do
      allow(Topics::Topic).
        to receive(:all).and_return([row.new('marker', 'Marker', word)])
      Disclosures::TopicMatch.rebuild
      ids = [Disclosures::Search.new(q: word),
             Disclosures::Search.new(q: word, body: body)].map do |search|
        [search.total, search.results.map(&:id)]
      end
      counts = [
        Disclosures::Search.new({}), Disclosures::Search.new(body: body)
      ].map { |search| search.facet(:topic) }
      get '/documents.json', params: { q: word }
      [ids, counts, JSON.parse(response.body).map { |record| record['id'] }]
    end
    marker = [['marker', 'Marker', 1]]
    expect(found.call('quokkalive')).
      to eq([[[1, [base + 1]], [1, [base + 1]]],
             [marker, marker],
             [Disclosures::Document.find(base + 1).public_id]])
    expect(found.call('quokkacurrent')).
      to eq([[[1, [document.id]], [1, [document.id]]],
             [marker, marker],
             [document.public_id]])
    %w[quokkawithdrawn quokkahidden].each do |word|
      expect(found.call(word)).to eq([[[0, []], [0, []]], [[], []], []]), word
    end
  end

  it 'keeps the catalogue to the same statements however many authorities have documents' do
    # Core creates its internal admin authority on first use; creating it here
    # keeps that out of the counts.
    PublicBody.internal_admin_body
    pages = -> do
      get '/documents'
      browse = selects { get '/documents' }
      expect(response).to have_http_status(:ok)
      body = selects do
        get '/documents', params: { body: @feed_authority.url_name }
      end
      expect(response).to have_http_status(:ok)
      search = selects { get '/documents', params: { q: 'ledger' } }
      expect(response).to have_http_status(:ok)
      [browse.size, body.size, search.size]
    end
    base = expand_catalogue(document, 60)
    spread_over_bodies(base, 15)
    few = pages.call
    spread_over_bodies(base, 45)
    expect(pages.call).to eq(few)
    expect(few.max).to be <= 40
  end

  it 'retains fresh public counts, no-store responses and private source denials' do
    %w[/documents /documents.json /documents.atom].each do |path|
      get path
      expect(response).to have_http_status(:ok)
      expect(response.headers['Cache-Control']).to eq('private, no-store')
      expect(response.headers['Set-Cookie']).to be_blank
      expect(response.body).
        not_to include('Private source marker', 'Private requester marker')
    end
    document.update_columns(state: 'withdrawn')
    get '/documents.json'
    expect(JSON.parse(response.body)).to eq([])
    expect(Disclosures::Search.new({}).facet(:kind)).to eq([])
    get "/request/#{@feed_source.url_title}.json"
    expect(response).to have_http_status(:not_found)
  end

  it 'loads only the preview and still offers every document' do
    expand_catalogue(document, 45)
    loaded = 0
    listener = ->(*, event) do
      if event[:class_name] == 'Disclosures::Document'
        loaded += event[:record_count]
      end
    end

    event = 'instantiation.active_record'
    ActiveSupport::Notifications.subscribed(listener, event) do
      get '/'
      expect(loaded).to eq(4)
      expect(Nokogiri::HTML(response.body).css('.paper__title').size).to eq(4)

      loaded = 0
      get public_body_path(@feed_authority)
      expect(loaded).to eq(6)
      html = Nokogiri::HTML(response.body)
      expect(html.css('.document-result').size).to eq(5)
      expect(html.at_css('.body-more a')).to be_present

      loaded = 0
      get '/documents/000000000045'
      expect(loaded).to be <= 4
      expect(Nokogiri::HTML(response.body).css('.document-card__title').size).
        to eq(2)
    end
  end

  it 'keeps feed links in Help and explains the crawler restrictions' do
    get '/documents', params: { q: 'ledger' }
    html = Nokogiri::HTML(response.body)
    expect(html.at_css('.documents a[rel=help]')).to be_nil
    get '/help/api'
    expect(response.body).to include('Do not crawl', '/robots.txt')
    link = Nokogiri::HTML(response.body).
      at_css('a[type="application/json"][href*="mode=publications"]')
    expect(link['href']).to eq(feed_path)
    get link['href']
    expect(assert_feed(response).first['id']).to eq(document.public_id)
  end

  it 'keeps the page of results when only the filter count times out' do
    allow(Disclosures::SearchEntry.connection).to receive(:select_rows).
      and_wrap_original do |run, sql, *args, **opts|
        if sql.to_s.include?('WITH matched AS MATERIALIZED')
          raise ActiveRecord::QueryCanceled
        end

        run.call(sql, *args, **opts)
      end
    get '/documents', params: { q: 'ledger' }
    html = Nokogiri::HTML(response.body)
    expect(html.at_css('.document-result__title').text).
      to include(document.title)
    expect(html.text).to include('counting all matches took too long')
    expect(html.text).not_to include('No published documents match',
                                      'Browse all documents')
  end

  it 'reports timeouts once and never labels an incomplete list empty' do
    expect(Disclosures::SearchEntry).to receive(:transaction).once.
      and_raise(ActiveRecord::QueryCanceled)
    get '/documents', params: { q: 'ledger' }
    expect(response.body).to include('too broad')
    expect(response.body).not_to include('No published documents match')
  end

  it 'keeps a cancelled search distinct from a valid empty feed' do
    get '/documents.json', params: { q: 'zebracorn' }
    expect(response.parsed_body).to eq([])
    allow(Disclosures::SearchEntry).to receive(:transaction).
      and_raise(ActiveRecord::QueryCanceled)

    %w[/documents.atom /documents.json].each do |url|
      get url, params: { q: 'ledger' }
      expect(response).to have_http_status(:service_unavailable)
      expect(response.headers['Retry-After']).to eq('60')
      expect(response.headers['Cache-Control']).to eq('private, no-store')
    end
    expect(response.parsed_body.fetch('error')).to include('timed out')
  end

  it 'keeps Atom in display order without loading previews or sources' do
    base = expand_catalogue(document, 6)
    Disclosures::Document.find(base + 2).update_columns(
      title: Disclosures::Document.find(base + 6).title
    )
    [{}, { q: 'ledger' }].each do |params|
      expected = Disclosures::Search.new(params).results.map(&:public_id)
      queries = selects { get '/documents.atom', params: params }
      expect(response).to have_http_status(:ok)
      entries = Nokogiri::XML(response.body).remove_namespaces!.css('entry id')
      expect(entries.map { |id| id.text.split('/').last }).to eq(expected)
      expect(queries.grep(/FROM "(?:foi_attachments|active_storage_blobs)"/)).
        to be_empty
    end
  end
end
