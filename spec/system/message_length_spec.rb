require 'spec_helper'
require 'integration/alaveteli_dsl'

RSpec.describe 'Character counts when writing to an authority', js: true do
  let(:owner) { FactoryBot.create(:pro_user) }
  let(:authority) { FactoryBot.create(:public_body) }
  let(:request) do
    FactoryBot.create(:info_request, user: owner, public_body: authority)
  end

  def paste(field, text)
    page.execute_script(<<~JS, field, text)
      const field = arguments[0]
      field.value = arguments[1]
      field.dispatchEvent(new Event("input", { bubbles: true }))
    JS
  end

  before do
    with_feature_enabled(:alaveteli_pro)
  end

  it 'allows a large paste to be saved, reopened, shortened and reviewed' do
    using_pro_session(login(owner)) do
      visit new_alaveteli_pro_info_request_path(
        public_body: authority.url_name, subject: 'Bus routes', step: 'write'
      )
      text = ('Café 🚍 9. ' * 299) + 'Park 2025.'
      paste(find_field('Your request'), text + '🚍')
      expect(page).to have_css('#request-length', text: '1 character over')
      expect(page).to have_css('#request-length [role=status]',
                               text: 'over the character limit',
                               visible: :all)
      click_button 'Save draft'
      expect(page).to have_content('Draft saved.')
      expect(page).to have_field('Your request', with: text + '🚍')
      expect(page).to have_css('#request-length.text-length-over')
      click_button 'Review request'
      expect(page).to have_css('#errorExplanation', text: '1 character over')
      expect(page).to have_no_button('Send request')
      expect(page).
        to have_css('#outgoing_message_letter:focus[aria-invalid=true]')
      expect(find_field('Your request')['aria-describedby']).
        to eq('request-length-error')
      paste(find_field('Your request'), text)
      expect(page).to have_css('#request-length', text: '3,000 of 3,000')
      expect(page).to have_css('#request-length [role=status]',
                               text: 'within the character limit',
                               visible: :all)
      expect(find_field('Your request')['aria-describedby']).
        to eq('request-length')
      expect(page).to have_no_css('#errorExplanation')
      expect(page).to have_no_css('#outgoing_message_letter[aria-invalid=true]')
      click_button 'Review request'
      expect(page).to have_button('Send request')
    end
  end

  it 'keeps a separate title error when the overage changes' do
    using_pro_session(login(owner)) do
      visit new_alaveteli_pro_info_request_path(
        public_body: authority.url_name, subject: 'Bus routes', step: 'write'
      )
      fill_in 'Subject', with: ''
      text = 'Park 2025.' * 300
      paste(find_field('Your request'), text + 'AB')
      click_button 'Review request'
      expect(page).to have_css('#request-length-error',
                               text: '2 characters over')
      paste(find_field('Your request'), text + 'A')
      expect(page).to have_no_css('#request-length-error')
      expect(page).to have_css('#errorExplanation', text: 'summary')
      expect(page).to have_css('#request-length', text: '1 character over')
    end
  end

  it 'counts the batch template before replacing the authority name' do
    draft = FactoryBot.create(:draft_info_request_batch,
                              public_bodies: [authority], user: owner)
    using_pro_session(login(owner)) do
      visit new_alaveteli_pro_info_request_batch_path(draft_id: draft.id)
      field = find_field('Your request')
      paste(field, ('Park 2025.' * 300) + 'AB')
      expect(page).to have_css('#request-length', text: '2 characters over')
      click_button 'Preview and send request'
      expect(page).to have_css('#errorExplanation', text: '2 characters over')
      expect(find_field('Your request').value.length).to eq(3002)
    end
  end

  it 'keeps another body error linked to the field after shortening' do
    using_pro_session(login(owner)) do
      visit new_alaveteli_pro_info_request_path(
        public_body: authority.url_name, subject: 'Bus routes', step: 'write'
      )
      paste(find_field('Your request'), 'A' * 3001)
      click_button 'Review request'
      expect(page).to have_css('#request-length-error')
      paste(find_field('Your request'), 'A' * 3000)
      expect(page).to have_no_css('#request-length-error')
      expect(page).to have_css('#errorExplanation', text: 'lower case')
      field = find_field('Your request')
      expect(field['aria-invalid']).to eq('true')
      expect(field['aria-describedby']).to include('errorExplanation')
    end
  end

  it 'counts replies and includes the editable review introduction' do
    using_pro_session(login(owner)) do
      visit new_request_followup_path(request.url_title)
      expect(page).to have_css('#request-length', text: '0 of 10,000')
      paste(find_field('Your reply'), 'Park 2025.' * 200)
      expect(page).to have_css('#request-length',
                               text: 'information still missing')

      visit new_request_followup_path(request.url_title, internal_review: 1)
      field = find_field('Your review letter')
      expect(field.value.length).to be_positive
      expect(page).to have_css('#request-length',
                               text: "#{field.value.length} of 10,000")
      paste(field, 'Park 2025.' * 500)
      expect(page).to have_css('#request-length', text: 'Number the points')
      paste(field, ('Park 2025.' * 1000) + '🚍')
      expect(page).to have_css('#request-length', text: '1 character over')
      click_button 'Ask for review'
      expect(page).to have_css('#errorExplanation', text: '1 character over')
      expect(find_field('Your review letter').value.length).to eq(10_001)
    end
  end

  it 'keeps the Scottish preview and reason in sync without charging for them' do
    authority.update!(tag_string: 'local_council scottish_council scotland')
    using_pro_session(login(owner)) do
      visit new_request_followup_path(request.url_title, internal_review: 1)
      choose 'They held some back'
      expect(page).to have_css('#request-length', text: '0 of 10,000')
      text = ('Park 2025.' * 1000) + '🚍'
      paste(find_field('Anything to add?'), text)
      expect(page).to have_css('#request-length', text: '1 character over')
      expect(find('[data-review-letter-target="more"]').text).to eq(text)
      click_button 'Ask for review'
      expect(page).to have_css('#errorExplanation', text: '1 character over')
      expect(page).to have_checked_field('They held some back')
      expect(page).to have_field('Anything to add?', with: text)
    end
  end
end
