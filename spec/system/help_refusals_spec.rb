require 'spec_helper'

RSpec.describe 'The refusal checker, in a browser', js: true do
  before { HelpSite.root = Rails.root.join('spec/fixtures/help_site').to_s }
  after { HelpSite.reset_root! }

  it 'filters reasons live and hides the common strip while searching' do
    visit '/help/refusals?where=scotland'
    expect(page).to have_css('.refusal-common', visible: :visible)
    expect(page).to have_css('.refusal-group .help-rows li', count: 3)

    fill_in 'refusal-find', with: 's25'
    expect(page).to have_no_css('.refusal-common', visible: :visible)
    expect(page).to have_css('.refusal-group .help-rows li', count: 1,
                                                             text: 'shelf')

    fill_in 'refusal-find', with: 's.25(1).'
    expect(page).to have_css('.refusal-group .help-rows li', count: 1,
                                                             text: 'shelf')

    fill_in 'refusal-find', with: 'Section 25(1) FOISA'
    expect(page).to have_css('.refusal-group .help-rows li', count: 1,
                                                             text: 'shelf')

    fill_in 'refusal-find', with: 'Section 25(1) FOIA'
    expect(page).
      to have_css('.help-none', text: 'Check the type of public body')

    fill_in 'refusal-find', with: 'manifestly unreasonable'
    expect(page).to have_css('.refusal-group .help-rows li', count: 1,
                                                             text: 'cost')

    fill_in 'refusal-find',
            with: 'Environmental Information (Scotland) Regulations ' \
                  '2004 10(4)(b)'
    expect(page).to have_css('.refusal-group .help-rows li', count: 1,
                                                             text: 'cost')

    fill_in 'refusal-find', with: 'zeppelin'
    expect(page).to have_css('.help-none', visible: :visible)

    fill_in 'refusal-find', with: ''
    expect(page).to have_css('.refusal-common', visible: :visible)
    expect(page).to have_css('.refusal-group .help-rows li', count: 3)
  end

  it 'steps through questions in a Turbo Frame, tracks answers, and focuses' do
    visit '/help/refusals/cost?where=scotland&law=foisa'
    expect(page).to have_css('h2.refusal-question__title',
                             text: 'Did they give an estimate of the cost?')

    click_link 'Yes, they gave a figure'
    expect(page).to have_css('h2.refusal-question__title',
                             text: 'Did they suggest how to ask for less?')
    expect(page).to have_css('.refusal-trail li', count: 1)
    expect(page.evaluate_script('document.activeElement.tagName')).to eq('H2')

    click_link 'No'
    expect(page).to have_css('.refusal-outcome h2',
                             text: 'Ask them how to make it smaller')
    expect(page.evaluate_script('document.activeElement.tagName')).to eq('H2')

    find('details.refusal-trail-details summary').click
    first('.refusal-trail a', text: 'Change').click
    expect(page).to have_css('h2.refusal-question__title',
                             text: 'Did they give an estimate of the cost?')
  end

  it 'keeps the letter available and explains how to copy when clipboard access fails' do
    visit '/help/refusals/cost?where=scotland&law=foisa'
    click_link 'Yes, they gave a figure'
    click_link 'No'
    expect(page).to have_css('.refusal-letter')
    page.execute_script(<<~JS)
      Object.defineProperty(navigator, 'clipboard', {
        configurable: true, value: { writeText: () => Promise.reject() }
      })
    JS
    click_button 'Copy wording'
    expect(page).
      to have_css('.refusal-copy [role="status"]', text: 'Select and copy')
    expect(page).to have_css('.refusal-letter')
    page.execute_script(<<~JS)
      navigator.clipboard.writeText = (text) => { window.copied = text; return Promise.resolve() }
    JS
    click_button 'Copy wording'
    expect(page).to have_css('.refusal-copy [role="status"]', text: 'Copied')
    expect(page.evaluate_script('window.copied')).to include('Please tell me')
  end

  it 'clears radio vs checkboxes on multi-part questions' do
    visit '/help/refusals/on-the-shelf?where=scotland'
    check 'It is in the catalogue'
    check 'It is in another library'
    choose 'They did not say'
    expect(page).to have_unchecked_field('It is in the catalogue')
    expect(page).to have_unchecked_field('It is in another library')

    check 'It is in the catalogue'
    check 'It is in another library'
    expect(page).to have_unchecked_field('They did not say')
    click_button 'Continue'
    expect(page).to have_css('.refusal-part',
                             text: 'Part 1 of 2: It is in the catalogue')

    click_link 'Back'
    expect(page).to have_checked_field('It is in the catalogue')
    expect(page).to have_checked_field('It is in another library')

    click_button 'Continue'
    expect(page).to have_css('.refusal-part',
                             text: 'Part 1 of 2: It is in the catalogue')
    expect(page.evaluate_script('document.activeElement.tagName')).to eq('H2')
    expect(page.evaluate_script('document.activeElement.textContent')).
      to eq('Did they tell you where to find it?')
    expect(page).to have_current_path(%r{a=0-1})
    page.go_back
    expect(page).to have_checked_field('It is in the catalogue')
    expect(page).to have_checked_field('It is in another library')

    page.go_forward
    expect(page).to have_css('.refusal-part',
                             text: 'Part 1 of 2: It is in the catalogue')
    page.go_back
    expect(page).to have_checked_field('It is in the catalogue')
    expect(page).to have_checked_field('It is in another library')
  end
end
