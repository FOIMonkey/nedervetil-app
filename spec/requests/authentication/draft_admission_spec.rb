require 'spec_helper'

RSpec.describe 'Anonymous draft admission', type: :request do
  include_context 'consider all requests remote'
  let(:authority) { FactoryBot.create(:public_body) }
  let(:origin) { { 'Origin' => "http://#{host}" } }

  def submit_letter(number, address: '192.0.2.1')
    post new_request_path, params: {
      submitted_new_request: 1,
      info_request: { title: "Invented library totals #{number}",
                      public_body_id: authority.id },
      outgoing_message: {
        body: "Dear Authority,\n" \
              "Please supply the invented library totals.\n" \
              "Yours faithfully,\n" \
              "Example Author"
      }
    }, headers: origin.merge('REMOTE_ADDR' => address)
  end

  describe 'when the classic form hands a letter to sign-in' do
    let(:title) { 'Parks maintenance schedule' }
    let(:letter) do
      text = "Please send the café schedule.\n\n\n" \
             "</textarea><b id='extra'>Example</b>\n"
      text + 'Context. '.ljust(100_000 - text.bytesize, 'More detail. ')
    end

    def submit(text, subject: title, preview: 0)
      post new_request_path, params: {
        submitted_new_request: 1, preview: preview,
        info_request: { title: subject, public_body_id: authority.id },
        outgoing_message: { body: text }
      }, headers: origin
    end

    def expect_editable(text, subject: title,
                        error: 'characters over the limit of 3,000')
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.headers['Cache-Control']).
        to include('private', 'no-store')
      document = Nokogiri::HTML(response.body)
      expect(document.at_css('#typeahead_search')['value']).to eq(subject)
      returned = document.at_css('#outgoing_message_body').text
      expect(returned.delete_prefix("\n")).to eq(text)
      expect(document.at_css('#extra')).to be_nil
      expect(ActionMailer::Base.deliveries).to be_empty
      expect(document.at_css('#errorExplanation').text.squish).to include(error)
      document
    end

    it 'shows the character excess first even above the draft storage limit' do
      expect(letter.bytesize).to eq(100_000)
      submit(letter + 'x', preview: 1)
      document = expect_editable(letter + 'x')
      expect(document.at_css('#request-length-error').text).
        to include('97,000 characters over the limit of 3,000')
      expect(document.at_css('#errorExplanation').text).not_to include('bytes')
      expect(PendingRequestDraft.count).to eq(0)
    end

    it 'protects the earlier draft when only outer whitespace is oversized' do
      submit_letter(1)
      earlier = PendingRequestDraft.sole
      text = 'Please send the schedule.'
      padded = text.rjust(100_001)
      submit(padded)
      document = expect_editable(padded, error: 'Remove extra spaces')
      expect(document.at_css('#request-length-error')).to be_nil
      expect(PendingRequestDraft.sole).to eq(earlier)
      submit(text)
      expect(response).to redirect_to(signup_path)
      expect(JSON.parse(PendingRequestDraft.sole.payload)['body']).to eq(text)
    end

    it 'preserves an earlier draft until both the byte and character limits fit' do
      submit_letter(1)
      earlier = PendingRequestDraft.last
      submit(letter + 'x')
      expect_editable(letter + 'x')
      expect(earlier.reload.claimed_at).to be_nil
      expect(JSON.parse(earlier.payload)['title']).
        to eq('Invented library totals 1')
      submit(letter)
      expect_editable(letter)
      expect(PendingRequestDraft.sole).to eq(earlier)
      corrected = 'Park 2025.' * 300
      submit(corrected + '🚍', preview: 1)
      document = expect_editable(corrected + '🚍', error: '1 character over')
      expect(document.at_css('#outgoing_message_body')['aria-describedby']).
        to eq('request-length-error')
      submit(corrected)
      expect(response).to redirect_to(signup_path)
      expect(JSON.parse(PendingRequestDraft.sole.payload)['body']).
        to eq(corrected)
    end

    it 'retains the text if the writer signed in from another tab' do
      writer = FactoryBot.create(:user)
      sign_in(writer)
      submit(letter + 'x')
      expect_editable(letter + 'x')
      long = ('Park 2025.' * 300) + '🚍'
      submit(long)
      expect_editable(long, error: '1 character over')
      expect(writer.draft_info_requests).to be_empty
      expect(PendingRequestDraft.count).to eq(0)
      submit('Please send the café schedule.')
      expect(response).to have_http_status(:redirect)
      expect(writer.draft_info_requests.sole.body).
        to eq('Please send the café schedule.')
    end

    it 'identifies an oversized summary and retains the letter' do
      sign_in(FactoryBot.create(:user))
      subject = 'Plan ' + ('é' * 498)
      submit('Please send the plan.', subject: subject)
      expect_editable('Please send the plan.',
                      subject: subject, error: '200 characters')
      expect(PendingRequestDraft.count).to eq(0)
    end
  end

  it 'replaces the previous browser-owned body and admits only ten posts per IP' do
    10.times do |number|
      submit_letter(number)
      expect(response).to redirect_to(signup_path)
      expect(PendingRequestDraft.count).to eq(1)
    end
    kept = PendingRequestDraft.last
    expect { submit_letter(11) }.not_to change(PendingRequestDraft, :count)
    expect(response).to have_http_status(:too_many_requests)
    expect(JSON.parse(kept.reload.payload)['title']).
      to eq('Invented library totals 9')
    expect(ActionMailer::Base.deliveries).to be_empty
    travel 11.minutes do
      submit_letter(12)
      expect(response).to redirect_to(signup_path)
      expect(PendingRequestDraft.count).to eq(1)
    end
  end

  it 'does not let clearing the browser state bypass the IP limit' do
    10.times do |number|
      reset!
      submit_letter(number)
      expect(response).to redirect_to(signup_path)
    end
    reset!
    expect { submit_letter(11) }.not_to change(PendingRequestDraft, :count)
    expect(response).to have_http_status(:too_many_requests)
  end

  it 'refuses an incomplete form without saving a draft' do
    [{ info_request: 'incomplete' }, { outgoing_message: ['incomplete'] },
     { info_request: { public_body_id: authority.id } }].each do |fields|
      post new_request_path, params: fields.merge(submitted_new_request: 1),
                             headers: origin
      expect(response).to have_http_status(:unprocessable_content)
    end
    expect(PendingRequestDraft.count).to eq(0)
  end

  it 'only charges the shared allowance when a draft can be saved' do
    counted = []
    allow(RequestController.cache_store).
      to receive(:increment).and_wrap_original do |original, key, *rest, **opts|
        counted << key if key.include?('anonymous-draft-site')
        original.call(key, *rest, **opts)
      end

    post new_request_path, headers: origin
    fields = {
      submitted_new_request: 1,
      info_request: { title: 'Library opening hours',
                      public_body_id: authority.id },
      outgoing_message: { body: 'Please send the library timetable.' }
    }
    post new_request_path, params: fields.merge(preview: 1), headers: origin
    expect(response).to have_http_status(:ok)
    post new_request_path, params: fields.merge(outgoing_message: { body: '' }),
                           headers: origin
    expect(response).to have_http_status(:unprocessable_content)
    expect(counted).to be_empty
    expect { submit_letter(1) }.to change(PendingRequestDraft, :count).by(1)
    expect(counted.size).to eq(1)
  end

  it 'caps site-wide admission even when addresses and browser state change' do
    100.times do |number|
      reset!
      submit_letter(number, address: "192.0.2.#{number + 1}")
      expect(response).to redirect_to(signup_path)
    end
    reset!
    expect do
      submit_letter(101, address: '192.0.2.101')
    end.not_to change(PendingRequestDraft, :count)
    expect(response).to have_http_status(:too_many_requests)
  end

  it 'does not charge GETs against admission or block an authenticated draft' do
    11.times { get new_request_path }
    10.times { |number| submit_letter(number) }
    sign_in(FactoryBot.create(:user))
    expect { submit_letter(11) }.to change(DraftInfoRequest, :count).by(1)
    expect(response).to have_http_status(:redirect)
  end

  it 'honors a valid draft transfer during sign-in despite another user’s stale browser draft' do
    user_a = FactoryBot.create(:user)
    user_b = FactoryBot.create(:user, email_confirmed: false, confirmed_at: nil)
    user_b.send_confirmation_instructions
    email_token = ActionMailer::Base.deliveries.last.body.decoded.
                  match(%r{/c/([^?\s<]+)})[1]

    # Capture a browser draft for User A in this browser session.
    submit_letter(1)
    draft_a = PendingRequestDraft.last
    draft_a.bind_to(user_a)

    # User B composed a draft in another browser and received a transfer token.
    other_session = {}
    draft_b = PendingRequestDraft.capture(other_session,
                                          title: 'User B transfer draft',
                                          body: 'Body B for transfer',
                                          public_body_id: authority.id)
    draft_b.bind_to(user_b)
    transfer = draft_b.transfer_token

    # User B confirms in this shared browser, storing pending_draft_transfer.
    post confirm_path(email_token: email_token, draft_claim: transfer),
         params: {
           confirm_user: { password: 'valid-new-password-123',
                           password_confirmation: 'valid-new-password-123' }
         },
         headers: origin
    expect(response).to redirect_to(signin_path)

    # User B signs in: claims User B's transfer draft, never User A's draft.
    post signin_path,
         params: { user_signin: { email: user_b.email,
                                  password: 'valid-new-password-123' } },
         headers: origin
    claimed = user_b.draft_info_requests.last
    expect(claimed).to be_present
    expect(claimed.title).to eq('User B transfer draft')
    expect(response).to redirect_to(
      new_alaveteli_pro_info_request_path(draft_id: claimed.id)
    )
    expect(user_a.draft_info_requests.count).to eq(0)
    expect(draft_a.reload.claimed_at).to be_nil

    # Ownership and single-use checks still hold after claiming.
    replay_session = { pending_draft_transfer: transfer }
    expect(PendingRequestDraft.claim(replay_session, user_b)).to be_nil
    expect(PendingRequestDraft.claim({ pending_draft_transfer: transfer },
                                     user_a)).to be_nil
  end
end
