require 'spec_helper'

RSpec.describe RefusalAdviceController do
  describe 'POST #create' do
    let(:info_request) { FactoryBot.create(:info_request) }
    let(:user) { info_request.user }

    let(:params) do
      {
        url_title: info_request.url_title,
        refusal_advice: {
          questions: {
            exemption: 'section-12', question_1: 'no', question_2: 'yes'
          },
          actions: {
            action_1: { suggestion_1: 'false', suggestion_2: 'true' },
            action_2: { suggestion_3: 'true', suggestion_4: 'false' },
            action_3: { suggestion_5: 'false' }
          },
          id: 'action_2'
        }
      }
    end

    let(:target) { { internal: 'followup' } }
    let(:action) { RefusalAdvice::Action.new(id: 'action_2', target: target) }

    before do
      allow(controller).to receive(:current_user).and_return(user)
      allow(RefusalAdvice).to receive(:default).
        and_return(double(actions: [action]))
    end

    shared_examples 'unavailable choice' do
      it 'offers a new choice without logging the unusable answer' do
        expect(info_request).not_to receive(:log_event)
        post :create, params: params
        expect(response).to have_http_status(:unprocessable_content)
      end
    end

    shared_examples 'internal target redirection' do
      context 'when internal followup target' do
        let(:target) { { internal: 'followup' } }

        it 'redirects to new followup action' do
          post :create, params: params
          expect(response).to redirect_to(
            new_request_followup_path(info_request.url_title)
          )
        end
      end

      context 'when internal followup target' do
        let(:target) { { internal: 'internal_review' } }

        it 'redirects to new internal review action' do
          post :create, params: params
          expect(response).to redirect_to(
            new_request_followup_path(
              info_request.url_title, internal_review: '1'
            )
          )
        end
      end

      context 'when new request target' do
        let(:target) { { internal: 'new_request' } }

        it 'redirects to new request action' do
          post :create, params: params
          expect(response).to redirect_to(
            new_request_to_body_path(
              url_name: info_request.public_body.url_name
            )
          )
        end
      end

      context 'when unknown internal target' do
        let(:target) { { internal: 'unknown' } }

        include_examples 'unavailable choice'
      end
    end

    shared_examples 'unavailable internal target' do
      %w[followup internal_review new_request unknown].each do |destination|
        context "with an internal #{destination} target" do
          let(:target) { { internal: destination } }

          include_examples 'unavailable choice'
        end
      end
    end

    shared_examples 'help page target redirection' do
      context 'when help page target' do
        let(:target) { { help_page: 'ico' } }

        it 'redirects to help page' do
          post :create, params: params
          expect(response).to redirect_to(help_general_path(template: 'ico'))
        end
      end
    end

    shared_examples 'external target redirection' do
      context 'when external target' do
        let(:target) { { external: 'http://www.writetothem.com/' } }

        it 'redirects to external page' do
          post :create, params: params
          expect(response).to redirect_to('http://www.writetothem.com/')
        end
      end
    end

    shared_examples 'unsupported target' do
      context 'when invalid target' do
        let(:target) { { invalid: 'invalid' } }

        include_examples 'unavailable choice'
      end
    end

    context 'when logged in as request owner' do
      before { sign_in user }

      context 'valid params' do
        before do
          allow(InfoRequest).to receive(:find_by!).and_return(info_request)
        end

        it 'finds info request' do
          expect(InfoRequest).to receive(:find_by!).with(
            url_title: info_request.url_title
          )

          post :create, params: params
        end

        it 'logs event with correctly parsed params' do
          expect(info_request).to receive(:log_event).with(
            'refusal_advice',
            user_id: user.id,
            questions: {
              exemption: 'section-12', question_1: 'no', question_2: 'yes'
            },
            actions: {
              action_1: { suggestion_1: false, suggestion_2: true },
              action_2: { suggestion_3: true, suggestion_4: false },
              action_3: { suggestion_5: false }
            },
            id: 'action_2'
          )

          post :create, params: params
        end

        include_examples 'internal target redirection'
        include_examples 'help page target redirection'
        include_examples 'external target redirection'
        include_examples 'unsupported target'
      end

      it 'ignores extra fields and logs only the permitted answers' do
        params.deep_merge!(refusal_advice: { invalid: true })
        allow(InfoRequest).to receive(:find_by!).and_return(info_request)
        expect(info_request).to receive(:log_event).
          with('refusal_advice', hash_excluding(:invalid))

        post :create, params: params
        expect(response).to have_http_status(:redirect)
      end

      it 'does not log malformed suggestions' do
        allow(InfoRequest).to receive(:find_by!).and_return(info_request)
        params[:refusal_advice][:actions] = { action_2: 'missing' }
        expect(info_request).not_to receive(:log_event)

        post :create, params: params
        expect(response).to have_http_status(:unprocessable_content)
      end

      context 'invalid url title param' do
        before { params.deep_merge!(url_title: 'invalid') }

        it 'cannot find info request' do
          expect { post :create, params: params }.to raise_error(
            ActiveRecord::RecordNotFound
          )
        end
      end

      context 'without refusal advice params' do
        before { params.delete(:refusal_advice) }

        it 'offers a fresh choice' do
          post :create, params: params
          expect(response).to have_http_status(:unprocessable_content)
        end
      end

      context 'without url title param' do
        before { params.delete(:url_title) }

        include_examples 'unavailable internal target'
        include_examples 'help page target redirection'
        include_examples 'external target redirection'
        include_examples 'unsupported target'
      end
    end

    context 'when logged in as non-request owner' do
      let(:user) { FactoryBot.create(:user) }
      before { sign_in user }

      it 'raises ActiveRecord::RecordNotFound' do
        expect {
          post :create, params: params
        }.to raise_error(ActiveRecord::RecordNotFound)
      end

      context 'without url title param' do
        before { params.delete(:url_title) }

        include_examples 'unavailable internal target'
        include_examples 'help page target redirection'
        include_examples 'external target redirection'
        include_examples 'unsupported target'
      end
    end

    context 'when logged out' do
      let(:user) { nil }

      it 'raises ActiveRecord::RecordNotFound' do
        expect {
          post :create, params: params
        }.to raise_error(ActiveRecord::RecordNotFound)
      end

      it 'does not save a sign-in return' do
        returns = AuthenticationReturn.count
        expect {
          post :create, params: params
        }.to raise_error(ActiveRecord::RecordNotFound)
        expect(AuthenticationReturn.count).to eq(returns)
      end

      context 'without url title param' do
        before { params.delete(:url_title) }

        include_examples 'unavailable internal target'
        include_examples 'help page target redirection'
        include_examples 'external target redirection'
        include_examples 'unsupported target'
      end
    end
  end
end
