require 'spec_helper'

RSpec.describe 'Home’s figures', feature: :alaveteli_pro do
  include_context 'with lean attention predictions'

  let(:user) { FactoryBot.create(:pro_user, trusted: true) }
  let(:start) { Time.zone.parse('2026-09-07 10:00') }
  let(:today) { Time.zone.parse('2026-10-09 12:00') }

  def sent(person = user, at: start)
    travel_to(at) { FactoryBot.create(:info_request, user: person) }
  end

  def replied(request, count: 1)
    count.times do |n|
      travel_to(today - (3 - n).days) { lean_response(request, 'REVIEW') }
    end
    request
  end

  def needs_clarifying(person = user)
    request = sent(person)
    travel_to(today - 5.days) do
      lean_response(request, 'SKIP')
      request.reload.set_described_state('waiting_clarification')
    end
    request
  end

  def late(person = user)
    sent(person)
  end

  def coming_up(person = user, days_ago: 2)
    sent(person, at: today - days_ago.days)
  end

  def visit(path)
    travel_to(today) { get path }
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def home
    visit(alaveteli_pro_dashboard_path)
  end

  def spots(page)
    page.css('.home-spots li').map do |cell|
      [cell.text.squish, cell.at_css('a')&.[]('href')]
    end
  end

  def ids(nodes)
    nodes.map { |node| node['data-request-id'].to_i }
  end

  def unread_ids
    travel_to(today) do
      Deadlines::Piles.for(user)[:needs].flat_map(&:unread).map(&:id).sort
    end
  end

  before { travel_to(today) { sign_in(user) } }

  context 'with four requests that need the requester and three late' do
    let!(:twice) { replied(sent, count: 2) }
    let!(:once) { replied(sent) }
    let!(:again) { replied(sent) }
    let!(:clarify) { needs_clarifying }
    let!(:lates) { Array.new(3) { late } }
    let!(:soon) { [coming_up(days_ago: 3), coming_up(days_ago: 1)] }

    it 'heads the list with its total and how it splits, counting each request once' do
      page = home
      needs = page.at_css('#home-needs')
      expect(needs.at_css('h2').text.squish).
        to eq('Needs attention 7: 4 need you, 3 late')
      expect(needs.css('[data-request-id]').size).to eq(7)
      expect(ids(needs.css('[data-request-id]')).uniq.size).to eq(7)
    end

    it 'counts each new reply, two on one request as two' do
      text, href = spots(home).first
      expect(text).to start_with('4 New replies From')
      expect(href).to eq(alaveteli_pro_info_requests_path(pile: :needs))
    end

    it 'opens the requests with new replies first, then the one asking for something, and reads nothing' do
      before = unread_ids
      expect(before.size).to eq(4)
      list = visit(spots(home).first.last)
      expect(list.at_css('.requests-piles [aria-current="page"]').text.squish).
        to eq('Needs you 4')
      rows = list.css('.pile__row')
      expect(ids(rows).first(3)).to contain_exactly(twice.id, once.id, again.id)
      expect(ids(rows).last).to eq(clarify.id)
      expect(rows.first.ancestors('details')).to be_empty
      expect(rows.find { |row| row['data-request-id'] == twice.id.to_s }.
               at_css('.pile__reason').text).to start_with('2 new replies')
      expect(unread_ids).to eq(before)
    end

    it 'opens every late request, though Home hides two of them under View more' do
      page = home
      hidden = page.css('#home-needs details.pile__more [data-request-id]')
      expect(ids(hidden)).to all(be_in(lates.map(&:id)))
      expect(hidden.size).to eq(2)

      text, href = spots(page).second
      expect(text).to start_with('3 Late Due')
      expect(href).to eq(alaveteli_pro_info_requests_path(pile: :overdue))
      list = visit(href)
      expect(list.at_css('.requests-piles [aria-current="page"]').text.squish).
        to eq('Late 3')
      expect(ids(list.css('.pile__row'))).to match_array(lates.map(&:id))
      expect(list.css('details .pile__row')).to be_empty
      expect(list.css('.pile__remind').size).to eq(3)
    end

    it 'brings a reminder sent from the Late list back to it' do
      list = visit(alaveteli_pro_info_requests_path(pile: :overdue))
      form = list.at_css(
        "[data-request-id='#{lates.first.id}'] form.pile__remind"
      )
      expect(form.at_css('input[name="return_to"]')['value']).to eq('late')
      ActionMailer::Base.deliveries.clear
      travel_to(today) { post form['action'], params: { return_to: 'late' } }
      expect(response).
        to redirect_to(alaveteli_pro_info_requests_path(pile: :overdue))
      expect(ActionMailer::Base.deliveries.size).to eq(1)
    end

    it 'opens Coming up at its section, soonest first' do
      text, href = spots(home).third
      expect(text).to start_with('2 Coming up Next')
      expect(href).to eq('#home-waiting')
      expect(ids(home.css('#home-waiting [data-request-id]'))).
        to eq(soon.map(&:id))
    end

    it 'shows another person none of it' do
      other = FactoryBot.create(:pro_user)
      travel_to(today) { sign_in(other) }
      page = home
      expect(page.css('.home-spots')).to be_empty
      expect(page.text).to include('No requests yet')
      [:needs, :overdue].each do |pile|
        expect(visit(alaveteli_pro_info_requests_path(pile: pile)).
                 css('.pile__row')).to be_empty
      end
    end
  end

  it 'leaves out another person’s requests' do
    other = FactoryBot.create(:pro_user)
    replied(sent(other))
    late(other)
    mine = late
    page = home
    expect(spots(page).map(&:first)).
      to eq(['0 New replies', '1 Late Due 5 Oct', '0 Coming up'])
    expect(page.at_css('#home-needs h2').text.squish).
      to eq('Needs attention 1: 1 late')
    expect(ids(visit(alaveteli_pro_info_requests_path(pile: :overdue)).
                 css('.pile__row'))).to eq([mine.id])
  end

  it 'gives a zero figure no link, with only late requests' do
    2.times { late }
    page = home
    expect(spots(page).map(&:last)).
      to eq([nil, alaveteli_pro_info_requests_path(pile: :overdue), nil])
    expect(page.css('.home-spots a[href]').size).to eq(1)
    expect(page.at_css('#home-needs h2').text.squish).
      to eq('Needs attention 2: 2 late')
  end

  it 'opens only Coming up, with only requests in time' do
    coming_up
    page = home
    expect(spots(page).map(&:last)).to eq([nil, nil, '#home-waiting'])
    expect(page.at_css('#home-needs')).to be_nil
    expect(page.at_css('#home-waiting')).to be_present
  end

  it 'labels three new replies on two requests and opens both from New replies' do
    twice = replied(sent, count: 2)
    once = replied(sent)
    unread = unread_ids
    text, href = spots(home).first
    expect(text).to start_with('3 New replies')
    [home, visit(href)].each do |page|
      reasons = [twice, once].map do |request|
        page.at_css("[data-request-id='#{request.id}'] .pile__reason").
          text.squish
      end
      expect(reasons).to eq(['2 new replies', 'New reply'])
    end
    expect(ids(visit(href).css('.pile__row'))).
      to contain_exactly(twice.id, once.id)
    expect(unread_ids).to eq(unread)
  end

  it 'says one request needs the requester' do
    replied(sent)
    expect(home.at_css('#home-needs h2').text.squish).
      to eq('Needs attention 1: 1 needs you')
  end

  it 'shows no figures to a new account, and links none for a draft only' do
    expect(home.css('.home-spots')).to be_empty
    FactoryBot.create(:draft_info_request, user: user)
    expect(spots(home).map(&:last)).to eq([nil, nil, nil])
  end
end
