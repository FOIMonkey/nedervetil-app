require 'spec_helper'

RSpec.describe 'Request journey navigation', feature: :alaveteli_pro do
  include_context 'with incoming attention off'
  include_context 'with production error pages'
  include_context 'with document OCR off'

  let(:owner) do
    FactoryBot.create(:user, name: 'Rowan Requester', trusted: true)
  end
  let(:council) do
    FactoryBot.create(:public_body, name: 'Cowes Example Council',
                                    tag_string: 'local_council county_council')
  end
  let(:other) do
    FactoryBot.create(:public_body, name: 'Shetland Example Council')
  end
  let(:streets) { { 'topic' => 'streets', 'nation' => 'scotland' } }

  def page
    Nokogiri::HTML(response.body)
  end

  def view
    controller.view_context
  end

  def request_form_path(choices = {})
    new_alaveteli_pro_info_request_path(choices)
  end

  def destinations
    journey = view
    %w[request home about topics documents authorities elsewhere].
      index_with { |name| journey.request_journey_destination(name) }
  end

  def expect_inbox_journey(choices)
    carried = choices.empty? ? {} : { request_choice: choices }
    expect(view.request_journey_choices).to eq(choices)
    expect(view.make_request_path).to eq(request_form_path(choices))
    fresh = choices[:draft_id] ? {} : choices
    expect(view.make_request_path(other)).
      to eq(request_form_path(fresh.merge(public_body: other.url_name)))
    expect(destinations).to eq(
      'request' => request_form_path(choices),
      'home' => alaveteli_pro_dashboard_path(carried),
      'about' => help_about_path(carried),
      'topics' => topics_path(carried),
      'documents' => disclosure_documents_path(carried),
      'authorities' => authority_groups_path(carried),
      'elsewhere' => nil
    )
  end

  def expect_classic_journey
    expect(view.make_request_path).to eq(select_authority_path)
    expect(view.make_request_path(other)).
      to eq(new_request_to_body_path(url_name: other.url_name))
    expect(destinations).to eq(
      'request' => select_authority_path,
      'home' => alaveteli_pro_dashboard_path,
      'about' => help_about_path,
      'topics' => topics_path,
      'documents' => disclosure_documents_path,
      'authorities' => authority_groups_path,
      'elsewhere' => nil
    )
  end

  def nav_item(destination)
    html = view.request_journey_nav('Go', destination, id: 'go')
    item = Nokogiri::HTML.fragment(html).children.first
    [item.name, item.to_h, item.text]
  end

  def expect_nav_links(choices)
    carried = choices.empty? ? {} : { request_choice: choices }
    expect(nav_item('request')).
      to eq(['a', { 'id' => 'go', 'href' => request_form_path(choices) }, 'Go'])
    expect(nav_item('topics')).
      to eq(['a', { 'id' => 'go', 'href' => topics_path(carried) }, 'Go'])
  end

  def nav_button(form, name, value)
    ['button',
     { 'name' => name, 'type' => 'submit', 'id' => 'go', 'form' => form,
       'value' => value, 'class' => 'request-nav-action' },
     'Go']
  end

  def expect_nav_buttons(form:, step:)
    expect(nav_item('request')).to eq(nav_button(form, 'journey_step', step))
    expect(nav_item('topics')).
      to eq(nav_button(form, 'journey_destination', 'topics'))
  end

  def menu
    %w[make-request-link dashboard-link].map do |id|
      item = page.at_css("##{id}")
      item.name == 'a' ? item['href'] : item.to_h.slice('form', 'name', 'value')
    end
  end

  def menu_links(choices)
    carried = choices.empty? ? {} : { request_choice: choices }
    [request_form_path(choices), alaveteli_pro_dashboard_path(carried)]
  end

  def menu_buttons(form, step)
    [{ 'form' => form, 'name' => 'journey_step', 'value' => step },
     { 'form' => form, 'name' => 'journey_destination', 'value' => 'home' }]
  end

  def published_document
    request = FactoryBot.create(:info_request, public_body: council,
                                               user: owner)
    message = AttachmentFixtures.deliver(
      request, [['records.txt', 'text/plain', 'Bin collection records']]
    )
    document = Disclosures::Creation.new(
      user: owner,
      attachment: message.get_attachments_for_display.first,
      kind: 'released_records'
    ).create!
    Disclosures::Publication.new(
      document.reload, user: FactoryBot.create(:admin_user)
    ).publish!
    document.reload
  end

  describe 'on a page that adds nothing (About)' do
    before { sign_in(owner) }

    it 'carries no choices when the address has none' do
      get help_about_path
      expect_inbox_journey({})
      expect_nav_links({})
      expect(menu).to eq(menu_links({}))
    end

    it 'builds each path from the choices in the address' do
      get help_about_path, params: {
        request_choice: { subject: 'Bin collections', public_body: 'cowes',
                          journey: { nation: 'wales' } }
      }
      expect(view.make_request_path).to eq(
        '/pro/info_requests/new?journey%5Bnation%5D=wales&public_body=cowes' \
        '&subject=Bin+collections'
      )
      expect(view.request_journey_destination('topics')).to eq(
        '/topics?request_choice%5Bjourney%5D%5Bnation%5D=wales' \
        '&request_choice%5Bpublic_body%5D=cowes' \
        '&request_choice%5Bsubject%5D=Bin+collections'
      )
    end

    it 'tidies each choice in the address' do
      get help_about_path, params: {
        request_choice: {
          subject: "  #{'s' * 250}  ", question: ' How many bins? ',
          public_body: council.url_name, draft_id: '12', from: '34',
          journey: { topic: 'streets', nation: 'wales',
                     holder: 'local_council' }
        }
      }
      choices = {
        draft_id: '12',
        from: '34', public_body: council.url_name,
        journey: { 'topic' => 'streets', 'nation' => 'wales',
                   'holder' => 'local_council' }
      }
      expect_inbox_journey(choices)
      expect_nav_links(choices)
      expect(menu).to eq(menu_links(choices))
    end

    it 'drops choices that are malformed' do
      get help_about_path, params: {
        request_choice: {
          subject: '   ', question: '', public_body: 'not a name!',
          draft_id: '12a', from: '-3',
          journey: { topic: 'nope', nation: 'mars', holder: 'nobody' }
        }
      }
      expect_inbox_journey({})
      get help_about_path, params: { request_choice: 'text' }
      expect_inbox_journey({})
    end

    it 'gives the choices to forms and other links in the same order' do
      get help_about_path, params: {
        request_choice: { journey: { nation: 'wales', topic: 'streets' },
                          public_body: 'cowes', from: '34',
                          subject: 'Bin collections' }
      }
      fields = Nokogiri::HTML.fragment(view.request_journey_hidden_fields).
        css('input').map { |input| [input['name'], input['value']] }
      expect(fields).to eq(
        [['request_choice[subject]', 'Bin collections'],
         ['request_choice[from]', '34'],
         ['request_choice[public_body]', 'cowes'],
         ['request_choice[journey][topic]', 'streets'],
         ['request_choice[journey][nation]', 'wales']]
      )
      expect(view.request_journey_link_path('/topics/streets?nation=wales',
                                            public_body: other)).
        to eq(topic_path('streets',
                         nation: 'wales',
                         request_choice: {
                           subject: 'Bin collections', from: '34',
                           public_body: other.url_name,
                           journey: { topic: 'streets', nation: 'wales' }
                         }))
    end
  end

  describe 'signed out' do
    it 'uses the classic request paths and carries nothing between pages' do
      get help_about_path, params: {
        request_choice: { subject: 'Bin collections' }
      }
      expect(view.request_journey_choices).to eq(subject: 'Bin collections')
      expect_classic_journey
      expect(nav_item('request')).
        to eq(['a', { 'id' => 'go', 'href' => select_authority_path }, 'Go'])
      expect(nav_item('topics')).
        to eq(['a', { 'id' => 'go', 'href' => topics_path }, 'Go'])
    end

    it 'does the same on a page that adds a choice' do
      get "/body/#{council.url_name}"
      expect(view.request_journey_choices).
        to eq(public_body: council.url_name)
      expect_classic_journey
    end
  end

  describe 'when a template sets @request_journey_pro, as the themes do' do
    let(:address) { { request_choice: { subject: 'Bin collections' } } }

    def rendered_path(flag)
      view.render(
        inline: "<% @request_journey_pro = #{flag} %><%= make_request_path %>"
      )
    end

    it 'follows the flag rather than the session when signed out' do
      get help_about_path, params: address
      expect(rendered_path(true)).
        to eq(request_form_path(address[:request_choice]))
      expect(rendered_path(false)).to eq(select_authority_path)
    end

    it 'follows the flag rather than the session when signed in' do
      sign_in(owner)
      get help_about_path, params: address
      expect(rendered_path(false)).to eq(select_authority_path)
    end
  end

  describe 'on the inbox list' do
    it 'passes the address choices through, as links' do
      sign_in(owner)
      get alaveteli_pro_info_requests_path, params: {
        request_choice: { subject: 'Bin collections' }
      }
      expect_inbox_journey(subject: 'Bin collections')
      expect_nav_links(subject: 'Bin collections')
      expect(menu).to eq(menu_links(subject: 'Bin collections'))
    end
  end

  describe 'on the request form' do
    let(:address) do
      { subject: 'From the address', question: 'From the address?',
        public_body: other.url_name, draft_id: '7', from: '5',
        journey: { topic: 'streets', holder: 'local_council' } }
    end

    before { sign_in(owner) }

    it 'has nothing to carry at Who, whatever the address says' do
      get new_alaveteli_pro_info_request_path, params: {
        request_choice: address
      }
      expect_inbox_journey({})
      expect_nav_links({})
      expect(menu).to eq(menu_links({}))
    end

    it 'keeps an existing subject out of Find and authority links' do
      draft = FactoryBot.create(:draft_info_request,
                                user: owner,
                                public_body: council,
                                title: 'PrivateMarker')
      get new_alaveteli_pro_info_request_path, params: {
        draft_id: draft.id, step: 'who', query: 'Example'
      }
      form = page.at_css('#authority_form[method=get]')
      expect(form.at_css('[name=draft_id]')['value']).to eq(draft.id.to_s)
      expect(form.css('[name=subject], [name=question]')).to be_empty
      expect(page.css('.authority-results__name')).not_to be_empty
      expect(page.css('a[href]').map { |a| a['href'] }.join).
        not_to include('PrivateMarker')
      expect(page.at_css('#make-request-link')['href']).
        to include("draft_id=#{draft.id}", 'step=who')
    end

    it 'does not put the title of a copied request in the Who menu' do
      previous = FactoryBot.create(
        :info_request, user: owner, title: 'CopiedMarker', public_body: council
      )
      get new_alaveteli_pro_info_request_path, params: { from: previous.id }
      expect(page.at_css('#authority_form')).to be_present
      expect(page.css('a[href]').map { |a| a['href'] }.join).
        not_to include('CopiedMarker')
      expect(page.at_css('#make-request-link')['href']).
        to include("from=#{previous.id}")
    end

    it 'excludes private POST fields if the authority is no longer found' do
      post new_alaveteli_pro_info_request_path, params: {
        public_body: 'no_such_authority', subject: 'PrivateMarker',
        question: 'QuestionMarker', query: 'Example', step: 'who'
      }
      expect(page.at_css('#authority_form')).to be_present
      expect(page.css('#authority_form [name=subject], ' \
                      '#authority_form [name=question]')).to be_empty
      expect(page.css('a[href]').map { |a| a['href'] }.join).
        not_to include('PrivateMarker', 'QuestionMarker')
    end

    it 'carries the authority, subject, question and topic at Subject' do
      get new_alaveteli_pro_info_request_path, params: {
        public_body: council.url_name, subject: 'Bin collections',
        question: 'How many bins were missed?', journey: streets,
        request_choice: address
      }
      expect_inbox_journey(
        subject: 'Bin collections', public_body: council.url_name,
        question: 'How many bins were missed?', journey: streets
      )
      expect_nav_buttons(form: 'subject_form', step: 'subject')
      expect(menu).to eq(menu_buttons('subject_form', 'subject'))
    end

    it 'carries a saved draft and its topic at Write request' do
      draft = FactoryBot.create(:draft_info_request,
                                user: owner, public_body: council,
                                title: 'Bin collections',
                                journey_context: streets)
      get new_alaveteli_pro_info_request_path, params: {
        draft_id: draft.id, request_choice: address
      }
      expect_inbox_journey(public_body: council.url_name,
                           draft_id: draft.id, journey: streets)
      expect_nav_buttons(form: 'write_form', step: 'write')
      expect(menu).to eq(menu_buttons('write_form', 'write'))
    end

    it 'carries the request being copied' do
      old = FactoryBot.create(:info_request, user: owner, public_body: council,
                                             title: 'Bin collections 2025')
      get new_alaveteli_pro_info_request_path, params: {
        from: old.id, public_body: council.url_name
      }
      follow_redirect!
      expect_inbox_journey(public_body: council.url_name,
                           draft_id: owner.draft_info_requests.last.id,
                           from: old.id)
      expect_nav_buttons(form: 'write_form', step: 'write')
    end

    it 'filters the fields containing private text in request logs' do
      filter = ActiveSupport::ParameterFilter.new(
        Rails.application.config.filter_parameters
      )
      filtered = filter.filter(
        'subject' => 'PrivateMarker',
        'question' => 'PrivateMarker',
        'info_request' => { 'title' => 'PrivateMarker' },
        'outgoing_message' => { 'letter' => 'PrivateMarker',
                                'body' => 'PrivateMarker' }
      )
      expect(filtered.to_s).not_to include('PrivateMarker')
    end

    it 'resumes the private subject after an unrelated document search' do
      post new_alaveteli_pro_info_request_path, params: {
        public_body: council.url_name, subject: 'Private draft wording',
        journey: streets, journey_destination: 'documents'
      }
      draft = owner.draft_info_requests.sole
      choices = { draft_id: draft.id, step: 'subject' }
      expect(response).to redirect_to(
        disclosure_documents_path(request_choice: choices)
      )
      expect(draft.journey_context).to eq(streets)
      expect(response.headers['Cache-Control']).to eq('private, no-store')
      get disclosure_documents_path, params: {
        request_choice: choices, q: 'Street lights', body: other.url_name
      }
      expect(response.body).not_to include('Private draft wording')
      get page.at_css('#make-request-link')['href']
      expect(page.at_css('#subject')['value']).to eq('Private draft wording')
      expect(page.at_css('.request-to').text).to include(council.name)
      expect(owner.info_requests).to be_empty
    end

    def check_publications(**changes)
      post new_alaveteli_pro_info_request_path, params: {
        public_body: council.url_name, subject: 'Bus stops', check: '1',
        journey: streets
      }.merge(changes)
      expect(response).to have_http_status(:see_other)
      expect(CGI.unescape(response.location)).not_to include('Bus stops')
    end

    it 'checks only once when no matches take the user straight to Write' do
      expect(RequestJourney::Suggestions).
        to receive(:new).once.and_call_original
      check_publications
      draft = owner.draft_info_requests.sole
      expect(response).to redirect_to(
        new_alaveteli_pro_info_request_path(draft_id: draft.id, step: 'write')
      )
      follow_redirect!
      expect(page.at_css('#info_request_title')['value']).to eq('Bus stops')
    end

    it 'gives the frame a private editor address without fetching it twice' do
      post new_alaveteli_pro_info_request_path,
           params: { public_body: council.url_name, subject: 'Bus stops',
                     check: '1' },
           headers: { 'Turbo-Frame' => 'publication-check' }
      expect(response).to have_http_status(:created)
      expect(response.body).to be_empty
      expect(response.headers['Cache-Control']).to eq('private, no-store')
      draft = owner.draft_info_requests.sole
      expect(response.location).to end_with(
        new_alaveteli_pro_info_request_path(draft_id: draft.id, step: 'write')
      )
    end

    it 'reuses an untouched subject on a repeat check without a draft ID' do
      check_publications
      first = response.location
      draft = owner.draft_info_requests.sole
      expect { check_publications }.not_to change(DraftInfoRequest, :count)
      expect(response.location).to eq(first)
      expect(draft.reload.updated_at).to eq(draft.created_at)
    end

    it 'reuses the same untouched subject across menu exits and Write' do
      fields = { public_body: council.url_name, subject: 'Bus stops',
                 journey: streets }
      post request_form_path, params: fields.merge(journey_destination: 'home')
      draft = owner.draft_info_requests.sole
      check_publications
      expect(response).to redirect_to(
        request_form_path(draft_id: draft.id, step: 'write')
      )
      choices = { draft_id: draft.id, step: 'subject' }
      post request_form_path,
           params: fields.merge(journey_destination: 'search')
      expect(response).to redirect_to(site_search_path(request_choice: choices))
      post request_form_path, params: fields.merge(step: 'who')
      expect(response).to redirect_to(
        request_form_path(draft_id: draft.id, step: 'who')
      )
      expect(owner.draft_info_requests.reload.sole).to eq(draft)
    end

    it 'protects later edits when an older subject form leaves via the menu' do
      check_publications
      draft = owner.draft_info_requests.sole
      draft.update!(body: 'Later private edits')
      post request_form_path, params: {
        public_body: council.url_name, subject: 'Bus stops', journey: streets,
        journey_destination: 'documents'
      }
      expect(draft.reload.body).to eq('Later private edits')
      fresh = owner.draft_info_requests.where.not(id: draft.id).sole
      choices = { draft_id: fresh.id, step: 'subject' }
      expect(response).to redirect_to(
        disclosure_documents_path(request_choice: choices)
      )
      expect(fresh.body).not_to include('Later private edits')
    end

    it 'leaves subsequent edits alone when the initial form is replayed' do
      check_publications
      draft = owner.draft_info_requests.sole
      draft.update!(body: 'A new private request')
      expect { check_publications }.to change(DraftInfoRequest, :count).by(1)
      expect(draft.reload.body).to eq('A new private request')
      fresh = owner.draft_info_requests.where.not(id: draft.id).sole
      expect(response.location).to include("draft_id=#{fresh.id}")
      expect(fresh.body).not_to include('A new private request')
    end

    it 'distinguishes the authority, subject, topic and question' do
      check_publications
      [{ public_body: other.url_name }, { subject: 'Cycle lanes' },
       { journey: { nation: 'wales' } }, { question: 'Where are they?' }].
        each do |changes|
          expect { check_publications(**changes) }.
            to change(DraftInfoRequest, :count).by(1)
          check_publications
        end
    end

    it 'starts a fresh draft after one is discarded' do
      check_publications
      owner.draft_info_requests.sole.destroy!
      expect { check_publications }.to change(DraftInfoRequest, :count).by(1)
    end

    it 'keeps draft wording out of review links and ignores URL suggestions' do
      draft = FactoryBot.create(
        :draft_info_request,
        user: owner, public_body: council, title: 'PrivateMarker'
      )
      get preview_new_alaveteli_pro_info_request_path(draft_id: draft.id)
      expect(page.css('a[href]').map { |a| a['href'] }.join).
        not_to include('PrivateMarker')
      expect(view.request_journey_choices).not_to have_key(:subject)
    end

    it 'keeps empty subjects out of the inbox and never sends from a step' do
      post new_alaveteli_pro_info_request_path, params: {
        public_body: council.url_name, subject: '',
        journey_destination: 'search'
      }
      expect(response).to have_http_status(:see_other)
      expect(owner.draft_info_requests).to be_empty
      expect(owner.info_requests).to be_empty
    end

    it 'does not let another user open or update a subject draft' do
      draft = FactoryBot.create(
        :draft_info_request, public_body: council, title: 'UnchangedMarker'
      )
      path = new_alaveteli_pro_info_request_path(draft_id: draft.id)
      get path
      expect(response).to have_http_status(:not_found)
      post path, params: { subject: 'Changed', journey_destination: 'search' }
      expect(response).to have_http_status(:not_found)
      expect(draft.reload.title).to eq('UnchangedMarker')
    end

    it 'keeps the body when changing the authority and subject' do
      text = RequestLetter.join('Please provide the list.', council.name,
                                owner.name)
      draft = owner.draft_info_requests.create!(
        public_body: council, body: text, title: 'List'
      )
      post new_alaveteli_pro_info_request_path, params: {
        public_body: other.url_name, subject: 'New list', draft_id: draft.id,
        journey_destination: 'search'
      }
      expect(draft.reload.public_body).to eq(other)
      expect(draft.title).to eq('New list')
      expect(draft.body).to eq(RequestLetter.join('Please provide the list.',
                                                   other.name, owner.name))
    end

    it 'gives links, not buttons, at Check and send' do
      draft = FactoryBot.create(:draft_info_request,
                                user: owner, public_body: council,
                                title: 'Bin collections',
                                journey_context: streets)
      get preview_new_alaveteli_pro_info_request_path, params: {
        draft_id: draft.id, request_choice: address
      }
      expect(response).to have_http_status(:ok)
      choices = { public_body: council.url_name, draft_id: draft.id,
                  journey: streets }
      expect_inbox_journey(choices)
      expect_nav_links(choices)
      expect(menu).to eq(menu_links(choices))
    end

    it 'gives buttons for the letter form when the letter has errors' do
      draft = FactoryBot.create(:draft_info_request,
                                user: owner, public_body: council,
                                title: 'Bin collections', body: nil)
      get preview_new_alaveteli_pro_info_request_path(draft_id: draft.id)
      expect(response).to have_http_status(:unprocessable_content)
      expect_inbox_journey(public_body: council.url_name, draft_id: draft.id)
      expect_nav_buttons(form: 'write_form', step: 'write')
      expect(menu).to eq(menu_buttons('write_form', 'write'))
    end

    it 'gives links when sending is refused' do
      newcomer = FactoryBot.create(:user, confirmed_not_spam: false)
      allow(AlaveteliConfiguration).
        to receive(:block_spam_requests).and_return(true)
      draft = FactoryBot.create(
        :draft_info_request,
        user: newcomer, public_body: council,
        title: '[HD] Watch Jason Bourne Online free MOVIE Full-HD'
      )
      reset!
      sign_in(newcomer)
      post alaveteli_pro_info_requests_path, params: {
        draft_id: draft.id, review_token: RequestJourney::Review.token(draft)
      }
      expect(response).to have_http_status(:unprocessable_content)
      choices = { public_body: council.url_name, draft_id: draft.id }
      expect_inbox_journey(choices)
      expect_nav_links(choices)
      expect(menu).to eq(menu_links(choices))
    end

    it 'gives letter-form buttons on the page for an authority that ' \
       'cannot be asked' do
      defunct = FactoryBot.create(:public_body, :defunct)
      get new_alaveteli_pro_info_request_path(public_body: defunct.url_name)
      expect_inbox_journey(public_body: defunct.url_name)
      expect_nav_buttons(form: 'write_form', step: 'write')
      expect(menu).to eq(menu_buttons('write_form', 'write'))
    end
  end

  describe 'on the documents search' do
    it 'keeps the draft on a redirect from an empty authority tab' do
      draft = FactoryBot.create(:draft_info_request, user: owner,
                                                     public_body: council)
      choices = { draft_id: draft.id, step: 'subject' }
      get public_body_documents_path(url_name: other.url_name),
          params: { request_choice: choices, q: 'Separate search' }
      expect(response).to redirect_to(
        public_body_path(other, request_choice: choices)
      )
      follow_redirect!
      expect(page.at_css('#make-request-link')['href']).
        to eq(request_form_path(choices))
    end

    it 'keeps only the draft return path through disclosure log results' do
      draft = FactoryBot.create(:draft_info_request, user: owner,
                                                     public_body: council,
                                                     title: 'PrivateMarker')
      9.times do |i|
        AuthorityGroups::ExternalRelease.create!(
          public_body: other, title: "Maintenance plans #{i}",
          keywords: 'road repairs', released_on: Date.new(2026, 1, 1),
          url: "https://council.example.invalid/plans/#{i}"
        )
      end
      choices = { draft_id: draft.id, step: 'subject' }
      options = { q: 'road repairs', request_choice: choices }
      get site_search_path, params: options
      expect(page.at_css('#make-request-link').text).to eq('Resume draft')
      get page.at_css('#found-releases .site-search__all a')['href']
      expect(page.at_css('#make-request-link')['href']).
        to eq(request_form_path(choices))
      id_field = '[name="request_choice[draft_id]"]'
      expect(page.at_css(".documents__search #{id_field}")['value']).
        to eq(draft.id.to_s)

      get disclosure_documents_path, params: options
      expect(page.at_css('.search-request')).to be_nil
      get page.at_css('.documents-kinds a[href*="disclosure_log"]')['href']
      get page.at_css('.documents-sort a')['href']
      expect(page.at_css('.documents-sort strong').text).to eq('Newest')
      step_field = '[name="request_choice[step]"]'
      expect(page.at_css(".documents-facets #{step_field}")['value']).
        to eq('subject')
      expect(page.at_css('.releases__title')['href']).not_to include('draft')
      expect(response.body).not_to include('PrivateMarker')
      expect(response.headers['Cache-Control']).
        to include('private', 'no-store')
      get page.at_css('.releases__authority')['href']
      expect(page.at_css(".body-search #{id_field}")['value']).
        to eq(draft.id.to_s)
      expect(page.at_css('.page-band__button')['href']).not_to include('draft')
      get page.at_css('#make-request-link')['href']
      expect(page.at_css('#subject')['value']).to eq('PrivateMarker')
      expect(page.at_css('.request-to__name').text).to include(council.name)
      expect(owner.draft_info_requests.sole).to eq(draft)
    end

    let(:address) do
      { subject: 'From the address', question: 'From the address?',
        public_body: other.url_name,
        journey: { nation: 'wales', holder: 'local_council' } }
    end

    before { sign_in(owner) }

    it 'carries the search words, authority, topic and nation' do
      get disclosure_documents_path, params: {
        q: 'Table tennis', body: council.url_name, topic: 'streets',
        group: 'scotland'
      }
      choices = { subject: 'Table tennis', public_body: council.url_name,
                  journey: streets }
      expect_inbox_journey(choices)
      expect_nav_links(choices)
      expect(menu).to eq(menu_links(choices))
    end

    it 'keeps the address choices that the search does not set' do
      get disclosure_documents_path, params: { request_choice: address }
      expect_inbox_journey(
        subject: 'From the address', question: 'From the address?',
        public_body: other.url_name,
        journey: { 'nation' => 'wales', 'holder' => 'local_council' }
      )
      get disclosure_documents_path, params: {
        q: 'Table tennis', body: council.url_name, topic: 'streets',
        request_choice: address
      }
      expect_inbox_journey(
        subject: 'Table tennis', question: 'From the address?',
        public_body: council.url_name,
        journey: { 'topic' => 'streets', 'nation' => 'wales',
                   'holder' => 'local_council' }
      )
    end

    it 'gives the choices to the search form in the same order' do
      get disclosure_documents_path, params: {
        q: 'Table tennis', body: council.url_name,
        request_choice: { question: 'From the address?', from: '5' }
      }
      names = Nokogiri::HTML.fragment(view.request_journey_hidden_fields).
        css('input').map { |input| input['name'] }
      expect(names).to eq(
        %w[request_choice[question] request_choice[from]
           request_choice[subject] request_choice[public_body]]
      )
    end
  end

  describe 'on a document page' do
    it 'carries the document’s authority in place of the address’s' do
      document = published_document
      sign_in(owner)
      get disclosure_document_path(document)
      expect_inbox_journey(public_body: council.url_name)
      expect(menu).to eq(menu_links(public_body: council.url_name))
      get disclosure_document_path(document), params: {
        request_choice: { subject: 'From the address',
                          public_body: other.url_name }
      }
      choices = { subject: 'From the address', public_body: council.url_name }
      expect_inbox_journey(choices)
      expect_nav_links(choices)
    end
  end

  describe 'on the topic pages' do
    before { sign_in(owner) }

    it 'carries the topic and nation' do
      get topic_path('streets', nation: 'scotland')
      expect_inbox_journey(journey: streets)
      expect_nav_links(journey: streets)
      expect(menu).to eq(menu_links(journey: streets))
      get topic_holders_path('streets', nation: 'scotland')
      expect_inbox_journey(journey: streets)
    end

    it 'keeps the address choices, except its topic and nation' do
      get topic_path('streets'), params: {
        request_choice: { subject: 'From the address',
                          journey: { nation: 'wales',
                                     holder: 'local_council' } }
      }
      expect_inbox_journey(
        subject: 'From the address',
        journey: { 'topic' => 'streets', 'nation' => 'england',
                   'holder' => 'local_council' }
      )
    end

    it 'adds nothing on the list of topics' do
      get topics_path, params: {
        nation: 'wales', request_choice: { subject: 'From the address' }
      }
      expect_inbox_journey(subject: 'From the address')
      expect_nav_links(subject: 'From the address')
    end
  end

  describe 'on an authority page' do
    it 'carries the authority in place of the address’s' do
      sign_in(owner)
      get "/body/#{council.url_name}"
      expect_inbox_journey(public_body: council.url_name)
      expect(menu).to eq(menu_links(public_body: council.url_name))
      get "/body/#{council.url_name}", params: {
        request_choice: { subject: 'From the address',
                          public_body: other.url_name }
      }
      choices = { subject: 'From the address', public_body: council.url_name }
      expect_inbox_journey(choices)
      expect_nav_links(choices)
    end
  end
end
