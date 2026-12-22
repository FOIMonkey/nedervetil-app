require 'spec_helper'

RSpec.describe 'Batch request page', type: :request do
  let(:first_public_body) { FactoryBot.create(:public_body) }
  let(:second_public_body) { FactoryBot.create(:public_body) }
  let(:bodies) { [first_public_body, second_public_body] }
  let!(:info_request_batch) do
    FactoryBot.create(:info_request_batch, title: 'Matched title',
                                           body: 'Matched body',
                                           public_bodies: bodies)
  end
  let(:pro_user) { FactoryBot.create(:pro_user) }
  let(:page) { Nokogiri::HTML(response.body) }

  # Signs in and checks it worked, so that a refusal which follows is the
  # page's own and not a failed sign-in.
  def heading
    page.at_css('h1.page-band__title').text
  end

  def request_titles
    page.css('.request_listing .head a').map { _1.text.strip }
  end

  def body_names
    page.css('.body_listing .head a').map { _1.text.strip }
  end

  def in_pro_area?
    page.at_css('body')['class'].to_s.split.include?('alaveteli-pro')
  end

  describe 'GET show' do
    # The requester's own private batch is shown in the inbox; the plain URL
    # redirects there.
    it 'is shown to its requester in the inbox' do
      sign_in info_request_batch.user
      get show_alaveteli_pro_batch_request_path(info_request_batch)
      expect(response).to have_http_status(:ok)
      expect(heading).to eq('Matched title - a batch request')
    end

    it 'sends its requester from the plain URL to that batch in the inbox' do
      sign_in info_request_batch.user
      get info_request_batch_path(info_request_batch)
      expect(response).to redirect_to(
        show_alaveteli_pro_batch_request_url(info_request_batch)
      )
      follow_redirect!
      expect(heading).to eq('Matched title - a batch request')
    end

    context 'when the batch has not been sent' do
      it 'lists the authorities it will go to' do
        sign_in info_request_batch.user
        get show_alaveteli_pro_batch_request_path(info_request_batch)
        expect(response.body).
          to include('Requests will be sent to the following bodies:')
        expect(body_names).to match_array(bodies.map(&:name))
        expect(request_titles).to be_empty
      end
    end

    describe 'the requests listed' do
      context 'when the batch has been sent' do
        before do
          FactoryBot.create(
            :info_request,
            title: 'First request',
            info_request_batch: info_request_batch,
            user: info_request_batch.user,
            public_body: first_public_body
          )
          FactoryBot.create(
            :info_request,
            title: 'Second request',
            info_request_batch: info_request_batch,
            user: info_request_batch.user,
            public_body: second_public_body
          )
          FactoryBot.create(
            :hidden_request,
            title: 'Hidden request',
            info_request_batch: info_request_batch,
            user: info_request_batch.user
          )
          FactoryBot.create(
            :requester_only_request,
            title: 'Requester only request',
            info_request_batch: info_request_batch,
            user: info_request_batch.user
          )
          info_request_batch.update!(sent_at: Time.zone.now)
        end

        context 'when viewed in the pro area' do
          before do
            sign_in info_request_batch.user
            get show_alaveteli_pro_batch_request_path(info_request_batch)
          end

          it 'lists the requests visible to the requester' do
            expect(request_titles).to match_array(
              ['First request', 'Second request', 'Requester only request']
            )
            expect(body_names).to be_empty
          end

          it 'leaves out requests hidden from the requester' do
            expect(request_titles).not_to include('Hidden request')
          end

          it 'counts only the requests visible to the requester' do
            expect(response.body).to include('Sent to 3 authorities')
          end
        end

        context 'when viewed by an admin' do
          let(:admin) { FactoryBot.create(:admin_user) }

          before do
            sign_in admin
            get info_request_batch_path(info_request_batch)
          end

          it 'includes hidden requests and counts all readable children' do
            expect(request_titles).to match_array(
              ['First request', 'Second request', 'Hidden request',
               'Requester only request']
            )
            expect(response.body).to include('to 4 authorities')
          end
        end
      end
    end

    context 'when some councils were not reached' do
      let(:third_public_body) { FactoryBot.create(:public_body) }
      let(:closed_body) do
        FactoryBot.create(:public_body, tag_string: 'defunct')
      end
      let(:bodies) do
        [first_public_body, second_public_body, third_public_body,
         closed_body]
      end

      def listing(title)
        page.css('.request_listing').
          find { _1.at_css('.head a').text.strip == title }.text.squish
      end

      before do
        batch = info_request_batch
        waiting = batch.create_request!(first_public_body)
        waiting.update!(title: 'Never sent')
        interrupted = batch.create_request!(second_public_body)
        interrupted.update!(title: 'Interrupted')
        message = interrupted.outgoing_messages.sole
        message.update_columns(send_started_at: Time.zone.now)
        message.record_email_failure(_(InfoRequestBatch::INTERRUPTED))
        failed = batch.create_request!(third_public_body)
        failed.update!(title: 'Failed')
        failed.outgoing_messages.sole.record_email_failure('Connection lost')
        batch.update!(sent_at: Time.zone.now)
        sign_in batch.user
        get show_alaveteli_pro_batch_request_path(batch)
      end

      it 'keeps a skipped authority in the summary when it reopens' do
        closed_body.update!(tag_string: '')
        get show_alaveteli_pro_batch_request_path(info_request_batch)
        expect(page.at_css('.info_request_batch__skipped').text).
          to include(closed_body.name)
      end

      it 'shows a successful send even when its event was never written' do
        request = info_request_batch.info_requests.find_by!(title: 'Never sent')
        request.outgoing_messages.sole.update_columns(status: 'sent')
        get show_alaveteli_pro_batch_request_path(info_request_batch)
        expect(response.body).to include('Sent to one authority')
        expect(listing('Never sent')).
          to include("Sent to #{first_public_body.name}")
      end

      it 'shows each council’s outcome without error' do
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('Sent to 0 authorities')
        expect(listing('Never sent')).to include('Waiting to be sent to')
        expect(listing('Interrupted')).
          to include('was interrupted, so it may or may not have arrived')
        expect(listing('Failed')).
          to include("Couldn’t be sent to #{third_public_body.name}")
        expect(page.at_css('.info_request_batch__skipped').text).
          to include(closed_body.name)
      end
    end

    describe 'when params[:pro] is true' do
      it 'is shown in the inbox area' do
        sign_in info_request_batch.user
        get show_alaveteli_pro_batch_request_path(info_request_batch)
        expect(response).to have_http_status(:ok)
        expect(in_pro_area?).to be true
      end
    end

    describe 'redirecting private batches' do
      context 'when showing requesters their own requests' do
        it 'redirects to the inbox version of the page, as it is private' do
          batch = FactoryBot.create(:info_request_batch,
                                    user: pro_user, public_bodies: bodies)
          sign_in pro_user
          get info_request_batch_path(batch)
          expect(response).
            to redirect_to show_alaveteli_pro_batch_request_url(batch)
        end

        it 'does the same for any account' do
          user = FactoryBot.create(:user)
          batch = FactoryBot.create(:info_request_batch,
                                    user: user, public_bodies: bodies)
          sign_in user
          get info_request_batch_path(batch)
          expect(response).
            to redirect_to show_alaveteli_pro_batch_request_url(batch)
        end
      end

      context "when showing someone else's request" do
        it 'is not found' do
          sign_in! pro_user
          get info_request_batch_path(info_request_batch)
          expect(response).to have_http_status(:not_found)
        end
      end
    end

    describe 'accessing private batches' do
      let(:batch) do
        FactoryBot.create(:info_request_batch,
                          public_bodies: bodies, user: pro_user)
      end
      let(:admin) { FactoryBot.create(:admin_user) }
      let(:other_pro_user) { FactoryBot.create(:pro_user) }
      let(:other_user) { FactoryBot.create(:user) }

      it 'allows the owner to access it' do
        sign_in pro_user
        get show_alaveteli_pro_batch_request_path(batch)
        expect(response).to have_http_status(:ok)
        expect(heading).to eq("#{batch.title} - a batch request")
      end

      it 'allows admins to access it' do
        sign_in admin
        get info_request_batch_path(batch)
        expect(response).to have_http_status(:ok)
        expect(heading).to eq("#{batch.title} - a batch request")
      end

      it 'is not found for other accounts like the owner' do
        sign_in! other_pro_user
        get info_request_batch_path(batch)
        expect(response).to have_http_status(:not_found)
      end

      it 'is not found for other accounts' do
        sign_in! other_user
        get info_request_batch_path(batch)
        expect(response).to have_http_status(:not_found)
      end

      it 'is not found for visitors who are not signed in' do
        get info_request_batch_path(batch)
        expect(response).to have_http_status(:not_found)
      end
    end
  end
end
