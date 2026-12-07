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
