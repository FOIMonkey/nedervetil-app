require 'spec_helper'

RSpec.describe 'Test authorities in the public directory', :search_index do
  include_context 'with production error pages'

  let!(:fixture) do
    FactoryBot.create(
      :public_body,
      name: 'Test Authority',
      short_name: 'TA', tag_string: 'test'
    )
  end
  let!(:council) do
    FactoryBot.create(
      :public_body,
      name: 'Test Valley Borough Council',
      short_name: 'TVBC', tag_string: 'district_council'
    )
  end

  it 'keeps real authorities and omits the test record throughout discovery' do
    get '/body/list/all', params: { public_body_query: 'Test' }
    expect(response.body).to include(council.name)
    expect(response.body).not_to include(fixture.name)
    expect(SiteSearch.new('Test').authorities.items).to include(council)
    expect(SiteSearch.new('Test').authorities.items).not_to include(fixture)
    names = CSV.parse(PublicBodyCSV.export, headers: true)['Name']
    expect(names).to include(council.name)
    expect(names).not_to include(fixture.name)
  end

  it 'returns 404 for the body, tabs, change links and new requests' do
    slug = fixture.url_name
    %W[/body/#{slug} /body/#{slug}.json /body/#{slug}/documents
       /body/#{slug}/foi-record /change_request/new/#{slug}
       /new/#{slug} /new/#{fixture.id}].each do |path|
      get path
      expect(response).to have_http_status(:not_found), path
      expect(response.body).not_to include(fixture.name)
    end
    post '/new', params: { submitted_new_request: '1',
                           info_request: { public_body_id: fixture.id,
                                           title: 'A question' },
                           outgoing_message: { body: 'A letter' } }
    expect(response).to have_http_status(:not_found)
  end

  it 'retains access through admin without exposing the public URL' do
    sign_in FactoryBot.create(:admin_user)
    get admin_body_path(fixture)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(fixture.name)
    get edit_admin_body_path(fixture)
    expect(response).to have_http_status(:ok)
    get "/body/#{fixture.url_name}"
    expect(response).to have_http_status(:not_found)
  end

  it 'checks aliases before redirecting and leaves admin lookup intact' do
    old = fixture.url_name
    fixture.update!(short_name: 'Hidden example')
    expect(fixture.url_name).not_to eq(old)
    expect(PublicBody.find_by_url_name_with_historic(old)).to eq(fixture)
    get "/body/#{old}"
    expect(response).to have_http_status(:not_found)
    expect(PublicBody.find(fixture.id)).to eq(fixture)
    expect(PublicBody.is_requestable).not_to include(fixture)
    expect(fixture.is_requestable?).to be(false)
    expect(fixture.not_requestable_reason).to eq('not_apply')
    fixture.update!(tag_string: '')
    expect(fixture.reload.is_requestable?).to be(true)
    get "/body/#{fixture.url_name}"
    expect(response).to have_http_status(:ok)
  end
end
