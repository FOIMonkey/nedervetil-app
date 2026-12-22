require 'spec_helper'

RSpec.describe 'Returning to refusal guidance', type: :request do
  it 'helps a reader recover from an outdated or incomplete choice' do
    expect(ExceptionNotifier).not_to receive(:notify_exception)

    [{}, { refusal_advice: 'old' }, { refusal_advice: { id: 'old' } },
     { refusal_advice: { questions: { date: 'today' } } }].each do |fields|
      post refusal_advice_path, params: fields

      expect(response).to have_http_status(:unprocessable_content)
      page = Nokogiri::HTML5(response.body)
      expect(page.at_css('.page-band__title').text).
        to include('no longer available')
      expect(page.at_css("a[href='#{help_unhappy_path}']")).to be_present
    end
  end

  it 'takes the owner back to the guidance for the same request' do
    record = FactoryBot.create(:info_request)
    sign_in record.user
    expect do
      post refusal_advice_path, params: {
        url_title: record.url_title, refusal_advice: { id: 'old' }
      }
    end.not_to change(record.info_request_events, :count)
    expect(response).to have_http_status(:unprocessable_content)
    path = help_unhappy_path(record.url_title)
    expect(Nokogiri::HTML5(response.body).at_css("a[href='#{path}']")).
      to be_present
  end
end
