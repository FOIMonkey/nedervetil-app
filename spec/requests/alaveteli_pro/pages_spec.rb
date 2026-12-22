require 'spec_helper'

RSpec.describe 'Pro pages', type: :request do
  describe 'GET show' do
    it 'redirects the former legal page to the public terms of use' do
      get pro_page_path('legal')
      expect(response).to redirect_to('/help/terms')
    end

    context 'when asked for a template that does not exist' do
      it 'is not found' do
        get pro_page_path('nope')
        expect(response).to have_http_status(:not_found)
      end
    end
  end
end
