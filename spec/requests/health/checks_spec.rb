require 'spec_helper'

RSpec.describe 'Health checks page', type: :request do
  describe 'GET index' do
    it 'returns a 200 if all health checks pass' do
      allow(HealthChecks).to receive_messages(ok?: true)
      get health_checks_path
      expect(response).to have_http_status(200)
    end

    it 'returns a 500 if the health check fails' do
      allow(HealthChecks).to receive_messages(ok?: false)
      get health_checks_path
      expect(response).to have_http_status(500)
    end

    it 'does not render a layout' do
      get health_checks_path
      expect(response.body).to include('<h1>Health Checks</h1>')
      expect(response.body).not_to include('<html')
      expect(response.body).not_to include('<body')
    end

    context 'with the application checks registered at boot' do
      let(:activity) { HealthChecks.all.grep(HealthChecks::Checks::PeriodCheck) }
      let(:operations) { HealthChecks.all - activity }
      let(:page) { Nokogiri::HTML5.fragment(response.body) }
      let(:activity_text) { page.at_css('.activity').text }
      let(:messages) { page.css('.activity li').map(&:text) }

      def last_activity_at(time)
        activity.each do |check|
          allow(check.subject).to receive(:call).and_return(time)
        end
      end

      before do
        expect(activity.length).to eq(3)
        expect(operations.length).to eq(5)
        operations.each do |check|
          allow(check).to receive(:ok?).and_return(true)
        end
        last_activity_at(nil)
      end

      it 'reports an empty day as advisory when registration is closed' do
        allow(ReadOnly).to receive(:feature?).with(:signups).and_return(true)
        get health_checks_path
        expect(response).to have_http_status(:ok)
        expect(page.css('.checks .check').size).to eq(5)
        expect(page.at_css('.checks').text).not_to include('OK? false')
        expect(activity_text).to include('Advisory', 'Sign-ups are closed')
        expect(messages.size).to eq(3)
        expect(messages).to all(include('never'))
        expect(activity_text).not_to include('OK?')
      end

      it 'keeps old activity visible without failing even when registration is open' do
        allow(ReadOnly).to receive(:feature?).with(:signups).and_return(false)
        last_activity_at(2.days.ago)
        get health_checks_path
        expect(response).to have_http_status(:ok)
        expect(messages.size).to eq(3)
        expect(messages).to all(include('over a day ago'))
        expect(activity_text).not_to include('Sign-ups are closed')
      end

      it 'shows new activity on the next request' do
        get health_checks_path
        expect(response).to have_http_status(:ok)
        allow(activity.last.subject).to receive(:call).and_return(Time.current)
        get health_checks_path
        expect(response).to have_http_status(:ok)
        expect(activity_text).
          to include('outgoing message was created in the last day')
      end

      it 'does not let recent activity mask a failed service' do
        last_activity_at(Time.current)
        allow(operations.first).to receive(:ok?).and_return(false)
        get health_checks_path
        expect(response).to have_http_status(:internal_server_error)
        expect(messages.size).to eq(3)
        expect(messages).to all(include('in the last day'))
        expect(page.at_css('.checks').text).to include('OK? false')
      end

      it 'still returns 500 for each individual operational failure on a quiet day' do
        operations.each do |failing|
          allow(failing).to receive(:ok?).and_return(false)
          get health_checks_path
          expect(response).to have_http_status(:internal_server_error)
          checks = Nokogiri::HTML5.fragment(response.body).at_css('.checks')
          expect(checks.text).to include(failing.failure_message)
          expect(checks.text.scan('OK? false').size).to eq(1)
          allow(failing).to receive(:ok?).and_return(true)
        end
      end
    end
  end
end
