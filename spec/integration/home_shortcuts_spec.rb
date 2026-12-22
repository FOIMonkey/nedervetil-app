require 'spec_helper'

RSpec.describe 'Home’s shortcuts to the request list', feature: :alaveteli_pro do
  include_context 'with incoming attention off'

  let(:user) { FactoryBot.create(:pro_user) }
  let(:drafts_path) do
    alaveteli_pro_info_requests_path(
      'alaveteli_pro_request_filter[filter]' => 'draft'
    )
  end

  def draft_for(person, title)
    FactoryBot.create(:draft_info_request, user: person, title: title)
  end

  def home
    get alaveteli_pro_dashboard_path
    Nokogiri::HTML(response.body)
  end

  def shortcuts(page)
    page.css('.page-band .dashboard-shortcuts a').
      map { |link| [link.text.squish, link['href']] }
  end

  def titles_at(path)
    get path
    Nokogiri::HTML(response.body).css('.pile__title').map { |t| t.text.squish }
  end

  before { sign_in(user) }

  it 'puts both beside the heading, before the figures, once each' do
    FactoryBot.create(:info_request, user: user)
    draft_for(user, 'Library opening hours')
    page = home

    expect(shortcuts(page)).to eq(
      [['View all requests', alaveteli_pro_info_requests_path],
       ['View 1 draft', drafts_path]]
    )
    band = page.at_css('.page-band')
    order = band.css('h1, .dashboard-shortcuts, .home-spots').
      map { |node| node.name == 'h1' ? 'h1' : node['class'] }
    expect(order).to eq(%w[h1 dashboard-shortcuts home-spots])
    expect(page.css("a[href='#{alaveteli_pro_info_requests_path}']").size).
      to eq(1)
    expect(page.css("a[href='#{drafts_path}']").size).to eq(1)

    search = page.at_css('.dashboard-filters form[role="search"]')
    expect(search['action']).to eq(alaveteli_pro_info_requests_path)
    expect(search.ancestors('.dashboard-filters').first.
             xpath('preceding-sibling::section')).not_to be_empty
  end

  it 'counts only the account’s own drafts, in words, and has no link at none' do
    FactoryBot.create(:info_request, user: user)
    draft_for(FactoryBot.create(:pro_user), 'Someone else’s draft')
    expect(shortcuts(home).map(&:first)).to eq(['View all requests'])

    drafts = Array.new(3) { |n| draft_for(user, "Draft #{n}") }
    expect(shortcuts(home).map(&:first)).
      to eq(['View all requests', 'View 3 drafts'])

    drafts.first.destroy
    expect(shortcuts(home).map(&:first)).
      to eq(['View all requests', 'View 2 drafts'])
  end

  it 'leads to the account’s own requests and drafts, not anyone else’s' do
    mine = FactoryBot.create(:info_request, user: user, title: 'Bus lanes')
    draft_for(user, 'Library opening hours')
    other = FactoryBot.create(:pro_user)
    FactoryBot.create(:info_request, user: other, title: 'Park benches')
    draft_for(other, 'Someone else’s draft')

    all, drafts = shortcuts(home).map(&:last)
    expect(titles_at(all)).to include(mine.title)
    expect(titles_at(all)).not_to include('Park benches')
    expect(titles_at(drafts)).to eq(['Library opening hours'])
  end

  it 'lets an account with only a draft find it' do
    draft_for(user, 'Library opening hours')
    page = home
    expect(page.at_css('.home-empty')).to be_nil
    expect(shortcuts(page)).to eq(
      [['View all requests', alaveteli_pro_info_requests_path],
       ['View 1 draft', drafts_path]]
    )
    expect(titles_at(drafts_path)).to eq(['Library opening hours'])
  end

  it 'leaves a new account’s Home as it was, with no shortcuts' do
    page = home
    expect(page.at_css('.dashboard-shortcuts')).to be_nil
    expect(page.at_css('.home-empty h2').text).to eq('No requests yet')
  end
end
