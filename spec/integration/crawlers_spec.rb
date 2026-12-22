require 'spec_helper'

RSpec.describe 'Public discovery files' do
  let(:origin) { 'https://directory.example:8443' }
  let(:streets) { '/topics/streets' }
  let(:potholes) { "#{streets}/how-many-potholes-did-the-council-fix" }
  let(:parking) { "#{streets}/how-many-parking-fines-were-issued-and-where" }

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = Pathname.new(dir)
      example.run
    end
  end

  before do
    allow(AlaveteliConfiguration).to receive(:domain).
      and_return('directory.example:8443')
    allow(AlaveteliConfiguration).to receive(:force_ssl).and_return(true)
    allow(PublicSitemap).to receive(:dir).and_return(@dir)
    HelpSite.root = Rails.root.join('spec/fixtures/help_site').to_s
  end

  after { HelpSite.reset_root! }

  def listed(path, within)
    get path, headers: { 'ACCEPT' => 'application/xml' }
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq('application/xml')
    doc = Nokogiri::XML(response.body, &:strict)
    ns = 'http://www.sitemaps.org/schemas/sitemap/0.9'
    urls = doc.xpath("/s:#{within}/s:loc", 's' => ns).map(&:text)
    expect(urls).to all(start_with("#{origin}/"))
    urls.map { _1.delete_prefix(origin) }
  end

  def numbered_files
    listed('/sitemap.xml', 'sitemapindex/s:sitemap')
  end

  def sitemap
    PublicSitemap.write!
    numbered_files.flat_map { listed(_1, 'urlset/s:url') }
  end

  it 'serves shared slash-prefixed rules and a separate training group' do
    expect(Topics::Content).not_to receive(:current)
    expect(HelpSite).not_to receive(:content)
    get '/robots.txt', headers: { 'ACCEPT' => 'text/plain' }
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq('text/plain')
    expect(response.body.lines.grep(/^User-agent: /).map(&:strip)).
      to eq(['User-agent: *', 'User-agent: GPTBot', 'User-agent: ClaudeBot'])
    shared, training = response.body.split('User-agent: GPTBot')
    paths = shared.scan(/^Disallow: (.*)$/).flatten
    expect(paths).to all(start_with('/'))
    expect(paths).to include('/profile', '/request/', '/search?', '/search/',
                             '/documents?', '/releases?', '/body/*?',
                             '/documents/*/pages/', '/documents/*/previews/',
                             '/help/refusals/*?', '/topics/*step=')
    expect(training).to include("User-agent: ClaudeBot\nDisallow: /\n")
    expect(response.body).to end_with("Sitemap: #{origin}/sitemap.xml\n")
  end

  it 'handles HEAD for each file without setting a session cookie' do
    PublicSitemap.write!
    %w[/robots.txt /sitemap.xml /sitemap-1.xml].each do |path|
      head path
      expect(response).to have_http_status(:ok)
      expect(response.body).to be_empty
      expect(response.headers['set-cookie']).to be_nil
    end
  end

  it 'offers public starting points and clean help and refusal pages' do
    expect(SiteSearch).not_to receive(:new)
    expect(Disclosures::Search).not_to receive(:new)
    expect(AuthorityGroups::ReleaseSearch).not_to receive(:new)
    paths = sitemap
    expect(paths).to eq(paths.uniq)
    expect(paths).to include('/', '/groups', '/body/list/all', '/documents',
                             '/releases', '/releases/about', '/topics',
                             streets, '/help', '/help/terms',
                             '/help/borrowing', '/help/borrowing/renewing',
                             '/help/words', '/help/refusals',
                             '/help/refusals/cost')
    expect(paths.grep(/\?/)).to all(match(%r{\A/topics/[^?]+\?nation=\w+\z}))
    expect(paths.grep(%r{\A/(admin|request|profile|user|search|report)})).
      to be_empty
  end

  it 'only lists questions with a source for the selected nation' do
    paths = sitemap
    vehicles = "#{streets}/how-many-abandoned-vehicles-were-removed"
    expect(paths).to include(vehicles, "#{parking}?nation=scotland")
    expect(paths).not_to include(parking)
    expect(paths.grep(/potholes|nation=england/)).to be_empty
  end

  it 'lists each listed authority under the name its page answers to' do
    PublicBody.internal_admin_body
    paths = sitemap
    expect(paths).to include('/body/tgq', '/body/dfh')
    expect(paths).not_to include('/body/etgq', '/body/edfh',
                                 '/body/internal_admin_authority')
    [{}, { 'ACCEPT' => '*/*' }].each do |headers|
      get '/body/tgq', headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('text/html')
    end
    get '/body/tgq.json'
    expect(response).to redirect_to('/documents.json?body=tgq')

    body = FactoryBot.create(:public_body, name: 'Riverside Council')
    expect(sitemap).to include("/body/#{body.url_name}")
    body.update!(tag_string: PublicBody::TEST_TAG)
    expect(sitemap).not_to include("/body/#{body.url_name}")
  end

  describe 'public documents' do
    include PublicationFeedHelpers
    include_context 'with document OCR off'

    let!(:document) { make_feed_document }
    let(:path) { "/documents/#{document.public_id}" }

    it 'lists only the reading page and drops it on the next build after withdrawal' do
      expect(sitemap.grep(%r{\A/documents/})).to eq([path])
      expect(response.body).not_to include('Private requester marker',
                                           'Private source marker',
                                           'Approved ledger', 'ledger.txt')
      get path, headers: { 'ACCEPT' => '*/*' }
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('text/html')

      Disclosures::Publication.new(document, user: @feed_admin).
        withdraw!(reason: 'Withdrawn by the requester')
      get '/sitemap-1.xml'
      expect(response.body).to include(path)
      get path
      expect(response).to have_http_status(:gone)
      get "#{path}/download"
      expect(response).to have_http_status(:not_found)
      expect(sitemap).not_to include(path)

      publish(document, by: @feed_admin)
      expect(sitemap).to include(path)
    end

    it 'omits drafts and documents whose source is hidden' do
      draft = delivered_document(@feed_source, 'draft.txt', 'text/plain',
                                 'Private draft')
      expect(sitemap.grep(%r{\A/documents/})).to eq([path])
      expect(response.body).not_to include(draft.public_id)

      @feed_source.update!(prominence: 'hidden')
      expect(sitemap.grep(%r{\A/documents/})).to be_empty
    end

    it 'omits a still-published document when its file is no longer public' do
      document.foi_attachment.update!(masking_failed_at: Time.current)
      expect(document.reload).to be_published
      expect(sitemap).not_to include(path)
    end
  end

  it 'serves the files as written until they are next built' do
    expect(sitemap).not_to include(potholes)
    question = TopicQuestion.find_by!(slug: potholes.split('/').last)
    question.update!(published: 'https://roads.example/tables')
    get '/sitemap-1.xml'
    expect(response.body).not_to include(potholes)
    expect(sitemap).to include(potholes, "#{potholes}?nation=wales")
    HelpSite.root = nil
    paths = sitemap
    expect(paths).to include('/help', '/help/officers', potholes)
    expect(paths.grep(%r{\A/help/(refusals|borrowing)})).to be_empty
    expect(@dir.children.map { _1.basename.to_s }).
      to contain_exactly('sitemap.xml', 'sitemap-1.xml')
  end

  it 'starts a new numbered file at the address limit and drops unused ones' do
    stub_const('PublicSitemap::LIMIT', 20)
    paths = sitemap
    files = numbered_files
    expect(files.size).to be > 2
    expect(files).to eq((1..files.size).map { "/sitemap-#{_1}.xml" })
    sizes = files.map { listed(_1, 'urlset/s:url').size }
    expect(sizes[0..-2]).to all(eq(20))
    expect(sizes.sum).to eq(paths.size)
    expect(paths).to eq(paths.uniq)

    stub_const('PublicSitemap::LIMIT', 50_000)
    expect(sitemap).to match_array(paths)
    expect(numbered_files).to eq(['/sitemap-1.xml'])
    get '/sitemap-2.xml'
    expect(response).to have_http_status(:not_found)
    expect(PublicSitemap).not_to receive(:file)
    %w[/sitemap-0.xml /sitemap-01.xml /sitemap-x.xml].each do |path|
      get path
      expect(response).not_to be_successful
    end
  end

  it 'answers 404 until the files have been built' do
    %w[/sitemap.xml /sitemap-1.xml].each do |path|
      get path
      expect(response).to have_http_status(:not_found)
      expect(response.body).to be_empty
    end
    get '/robots.txt'
    expect(response.body).to end_with("Sitemap: #{origin}/sitemap.xml\n")
  end

  it 'serves the same files to visitors and accounts on any incoming host' do
    PublicSitemap.write!
    other_host = { 'HTTP_HOST' => 'unrelated.example' }
    get '/sitemap.xml?q=private', headers: other_host
    expect(response.body).to include("<loc>#{origin}/sitemap-1.xml</loc>")
    expect(response.body).not_to match(/unrelated|private/)
    public_index = response.body
    get '/sitemap-1.xml?q=private&nation=wales', headers: other_host
    expect(response.body).to include("<loc>#{origin}/</loc>")
    expect(response.body).not_to match(/unrelated|private|contracts\.example/)
    expect(response.headers['cache-control']).to include('private', 'no-store')
    public_xml = response.body
    sign_in(FactoryBot.create(:user))
    get '/sitemap.xml'
    expect(response.body).to eq(public_index)
    get '/sitemap-1.xml'
    expect(response.body).to eq(public_xml)
  end

  it 'writes the configured scheme and host' do
    allow(AlaveteliConfiguration).to receive(:force_ssl).and_return(false)
    get '/robots.txt'
    expect(response.body).to include('Sitemap: http://directory.example:8443/')
    PublicSitemap.write!
    get '/sitemap.xml'
    expect(response.body).
      to include('<loc>http://directory.example:8443/sitemap-1.xml</loc>')
    get '/sitemap-1.xml'
    expect(response.body).to include('<loc>http://directory.example:8443/</loc>')
  end
end
