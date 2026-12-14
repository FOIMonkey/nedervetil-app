require 'spec_helper'
require 'integration/alaveteli_dsl'

# The find-an-authority and new request pages, whose scripts were inline
# jQuery with the debounce plugin.
RSpec.describe 'Starting a request', js: true do
  let(:body) { public_bodies(:geraldine_public_body) }

  it 'shows the limit and updates the classic form without clipping a paste' do
    visit new_request_to_body_path(url_name: body.url_name)
    expect(page).to have_css('.message-text-length', text: '3,000 characters')

    fill_in 'Your request', with: 'x' * 801
    expect(page).to have_css('.message-text-length.text-length-l',
                             text: '801 of 3,000 characters')

    fill_in 'Your request', with: 'x' * 3001
    expect(page).to have_css('.message-text-length.text-length-over',
                             text: '1 character over')
    expect(page).to have_content('Cut extra questions')
    expect(find_field('Your request').value.length).to eq(3001)
    fill_in 'Your request', with: 'x' * 2001
    expect(page).to have_css('.message-text-length.text-length-xl',
                             text: 'main question')
  end

  it 'updates the inbox hint on each threshold, including when shortening a draft' do
    owner = FactoryBot.create(:user)
    using_session(login(owner)) do
      visit new_alaveteli_pro_info_request_path(
        public_body: body.url_name, subject: 'Park repairs', step: 'write'
      )
      field = find_field('Your request')
      expect(page).to have_css('#request-subject-hint', text: '200 characters')
      expect(field['aria-describedby']).to eq('request-length')
      expect(field['maxlength']).to be_nil
      expect(page).to have_css('#request-length.text-length-s [role=status]')

      levels = { 799 => 's', 800 => 'l', 1999 => 'l', 2000 => 'xl',
                 3001 => 'over', 3003 => 'over', 3000 => 'xl', 700 => 's' }
      levels.each do |length, level|
        page.execute_script(<<~JS, field, length)
          const field = arguments[0]
          field.value = '🚍'.repeat(arguments[1])
          field.dispatchEvent(new Event('input', { bubbles: true }))
        JS
        expect(page).to have_css("#request-length.text-length-#{level}")
        count = length.to_fs(:delimited)
        if length > 3000
          expect(page).to have_css('#request-length',
                                   text: "#{length - 3000} character")
          expect(page).to have_button('Save draft', disabled: false)
        else
          expect(page).to have_css('#request-length', text: "#{count} of 3,000")
        end
        expect(field.value).to eq('🚍' * length)
      end

      padded = 'Please send.' + ("\n" * 20) + ('a' * 780)
      fill_in 'Your request', with: padded
      expect(page).to have_css('#request-length.text-length-l',
                               text: '812 of 3,000')
      expect(field.value).to eq(padded)
      expect(page).to have_button('Review request', disabled: false)
      expect(page).to have_button('Save draft', disabled: false)
    end
  end

  it 'checks the whole editable text of an older saved letter on load' do
    owner = FactoryBot.create(:user)
    draft = FactoryBot.create(:draft_info_request,
                              user: owner, public_body: body,
                              title: 'Park repairs',
                              body: 'Please send. ' * 160)
    using_session(login(owner)) do
      visit new_alaveteli_pro_info_request_path(draft_id: draft.id)
      expect(page).to have_css('#outgoing_message_body')
      expect(page).to have_css('#request-length.text-length-xl')
      fill_in 'Your request', with: 'Please send the park repairs schedule.'
      expect(page).to have_css('#request-length.text-length-s')
    end
  end

  it 'finds authorities as their name is typed', search_index: true do
    visit select_authority_path
    find_by_id('query').send_keys('Geraldine')
    within('#typeahead_response') do
      expect(page).to have_content(body.name)
    end
    expect(page).to have_current_path(select_authority_path)
  end

  # The results are a Turbo Frame that sends its links to the whole page.
  it 'opens a found authority in the whole page, not in the results', search_index: true do
    visit select_authority_path
    find_by_id('query').send_keys('Geraldine')
    within('#typeahead_response') do
      expect(page).to have_content(body.name)
      first('a[href]').click
    end
    expect(page).to have_no_current_path(select_authority_path)
  end
end
