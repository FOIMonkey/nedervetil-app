require 'spec_helper'

RSpec.describe Disclosures::Search do
  include PublicationFeedHelpers
  include_context 'with document OCR off'

  let!(:document) { make_feed_document }
  let!(:base) { expand_catalogue(document, 3) }

  def write(id, text)
    Disclosures::Page.where(document_id: id).update_all(text: text)
  end

  def found(params, per_page = described_class::PER_PAGE)
    search = described_class.new(params, per_page)
    [search.total, search.results.map(&:id)]
  end

  before do
    write(document.id, 'quokka register of parking permits')
    write(base + 1, 'parking permit quokka')
    write(base + 2, 'a permit for parking a quokka')
    write(base + 3, 'nothing about it')
  end

  it 'keeps the same order and page boundaries on either side of the ranking limit' do
    [2, 3].each do |limit|
      stub_const('Disclosures::Search::FULL_RANK_LIMIT', limit)
      1.upto(2) do |page|
        params = { q: 'quokka', page: page }
        expected = found(params, 2)
        search = described_class.new(params, 2)
        search.prepare_catalogue
        expect([search.total, search.results.map(&:id)]).to eq(expected)
      end
    end
  end

  it 'keeps the fetched page and its next link if the count budget is gone' do
    search = described_class.new({ q: 'quokka' }, 2)
    allow(search).to receive(:counts_sql).and_wrap_original do |run, *args|
      search.instance_variable_set(:@deadline, 0)
      run.call(*args)
    end
    expect(Disclosures::SearchEntry).to receive(:transaction).
      once.and_call_original
    search.prepare_catalogue
    expect(search).to be_timed_out
    expect(search.results.size).to eq(2)
    expect(search.pages).to eq(2)
    expect(search.hits).to be_empty
  end

  it 'answers a query of only excluded words with every other document' do
    expect(found(q: '-quokka')).to eq([1, [base + 3]])
    expect(found(q: '-quokka -nothing')).to eq([0, []])
  end

  it 'matches nothing for a query with no searchable words' do
    expect(found(q: 'the')).to eq([0, []])
    expect(found(q: '???')).to eq([0, []])
  end

  it 'matches all the words anywhere in a document' do
    expect(found(q: 'parking permit').first).to eq(3)
  end

  it 'leaves each filter out of its own counts and keeps it in the others' do
    kinds = Disclosures::Document::KIND_LABELS.keys
    other = (kinds - [document.kind]).first
    Disclosures::Document.where(id: base + 1).update_all(kind: other)
    search = described_class.new(q: 'quokka', kind: document.kind)
    counts = ->(key) do
      search.facet(key).to_h { |value, _, count| [value, count] }
    end

    expect(search.total).to eq(2)
    expect(counts[:kind]).to eq(document.kind => 2, other => 1)
    expect(counts[:year].values.sum).to eq(2)
  end

  it 'counts a chosen sector from every authority and the other filters within it' do
    tagged = Disclosures::Document.where(id: base + 1).pick(:public_body_id)
    PublicBody.find(tagged).add_tag_if_not_already_present('quokka_sector')
    matches = Disclosures::Document.
      where(id: [document.id, base + 1, base + 2]).
      where(public_body_id: tagged)
    search = described_class.new(q: 'quokka', sector: 'quokka_sector')
    counted = ->(key) { search.send(:counted, key).to_h }

    expect(search.total).to eq(matches.count)
    expect(counted['sector']).to include('quokka_sector' => matches.count)
    expect(counted['kind'].values.sum).to eq(matches.count)
  end

  context 'with a quoted phrase' do
    it 'finds exact matches only, with exact counts, while its words are in few documents' do
      search = described_class.new(q: '"parking permit"')

      expect(search.results.map(&:id)).
        to contain_exactly(document.id, base + 1)
      expect(search.total).to eq(2)
      expect(search).not_to be_total_capped
      expect(search.facet(:kind).sum { |_, _, count| count }).to eq(2)
    end

    context 'when its words are in more documents than are checked' do
      before { stub_const('Disclosures::Search::PHRASE_CANDIDATES', 1) }

      it 'still finds every exact match when they fit on the page, and counts them exactly' do
        search = described_class.new(q: '"parking permit"')

        expect(search.results.map(&:id)).
          to contain_exactly(document.id, base + 1)
        expect(search.total).to eq(2)
        expect(search).not_to be_total_capped
        expect(search.facet(:kind).sum { |_, _, count| count }).to eq(2)
      end

      it 'stops once the page is full, and shows the count as a lower bound without filter counts' do
        search = described_class.new({ q: '"parking permit"' }, 1)

        expect(search.results.size).to eq(1)
        expect(search).to be_total_capped
        expect(search.total).to eq(1)
        expect(search.pages).to eq(2)
        expect(search.shown_facets).to be_empty

        second = described_class.new({ q: '"parking permit"', page: 2 }, 1)
        expect(second.results.size).to eq(1)
        expect((search.results + second.results).map(&:id)).
          to contain_exactly(document.id, base + 1)
      end

      it 'runs no exact search once the bounded check has run out of time' do
        search = described_class.new(q: '"parking permit"')
        allow(search).to receive(:bounded_ids).
          and_raise(ActiveRecord::QueryCanceled)
        statements = []
        listener = ->(*, payload) { statements << payload[:sql] }
        ActiveSupport::Notifications.
          subscribed(listener, 'sql.active_record') { search.results }

        expect(search).to be_too_broad
        expect(statements.grep(/ORDER BY/).grep(/full_tsv @@/)).to be_empty
      end

      it 'fills the page from the checked documents alone when they hold enough matches' do
        stub_const('Disclosures::Search::PHRASE_CANDIDATES', 2)
        write(base + 2, 'parking permit for a quokka')
        statements = []
        listener = ->(*, payload) { statements << payload[:sql] }
        search = described_class.new({ q: '"parking permit"' }, 1)

        ActiveSupport::Notifications.subscribed(listener,
                                                'sql.active_record') do
          expect(search.results.map(&:id)).to eq([base + 2])
          expect(search).to be_total_capped
        end
        expect(statements.grep(/checked\.full_tsv/).size).to eq(1)
        exact_lists = statements.grep(/full_tsv @@/).grep(/ORDER BY/).
          grep_v(/regexp_replace/)
        expect(exact_lists).to be_empty
      end
    end
  end

  it 'reports a search that runs out of time, and leaves the transaction usable' do
    stub_const('Disclosures::Search::TIMEOUT', '50ms')
    allow(Disclosures::SearchEntry).to receive(:all).and_wrap_original do |all|
      all.call.where('(SELECT pg_sleep(1)::text) IS NOT NULL')
    end
    search = described_class.new(q: 'quokka')

    expect(search).to be_too_broad
    expect(search.total).to eq(0)
    expect(search.results).to be_empty
    expect(Disclosures::Document.count).to eq(4)
  end
end
