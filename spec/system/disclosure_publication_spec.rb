require 'spec_helper'
require 'integration/alaveteli_dsl'

RSpec.describe 'Publication progress', js: true do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include_context 'with document OCR off'

  def with_files
    owner = FactoryBot.create(:user)
    request = FactoryBot.create(:info_request, user: owner)
    files = [
      ['hours.txt', 'text/plain', 'Library opening hours'],
      ['dates.txt', 'text/plain', 'Bank holiday closures']
    ]
    reply = AttachmentFixtures.deliver(request, files)
    suggest_documents
    reply.get_attachments_for_display.each do |part|
      Disclosures::Creation.new(user: owner, attachment: part,
                                kind: 'released_records').create!
    end

    using_session(login(owner)) do
      visit publish_reply_path(url_title: request.url_title,
                               message_id: reply.id)
      expect(page).to have_text('Choose what to share')
      yield
    end
  end

  def with_pending_publication
    with_files do
      click_button 'Review both files'
      expect(page).to have_text('Waiting to start')
      perform_enqueued_jobs(only: Disclosures::RenderJob)
      expect(page).to have_text('Review and share')
      expect(page).to have_text('search results and AI answers')
      expect(page).to have_link('Redact information')
      privacy = 'Your original request and messages stay private.'
      expect(page).to have_no_text(privacy)
      find('summary', text: 'What stays private?').click
      expect(page).to have_text(privacy)
      click_button 'Share both documents'
      expect(page).to have_text('Waiting to start')
      expect(page).to have_current_path(%r{/work/\d+})
      yield
    end
  end

  it 'reviews only the selected file when the requester unticks one' do
    with_files do
      find('summary', text: 'Select files').click
      uncheck 'dates.txt'
      expect(page).to have_no_button('Review both files')
      click_button 'Review selected files'
      expect(page).to have_text('Waiting to start')
      perform_enqueued_jobs(only: Disclosures::RenderJob)

      expect(page).to have_button('Share document')
      expect(page).to have_text('hours.txt')
      expect(page).to have_no_text('dates.txt')
    end
  end

  it 'opens progress after submitting and advances to the public receipt' do
    with_pending_publication do
      perform_enqueued_jobs(only: Disclosures::PublishJob)

      expect(page).to have_text('Now public')
      expect(page).to have_css('.publish-receipt__status', text: 'Public',
                                                           count: 2)
    end
  end

  it 'stops on a busy response and leaves the manual progress link' do
    with_pending_publication do
      page.execute_script(<<~JS)
        const fetchNormally = window.fetch
        window.fetch = (url, options) => {
          if (options?.headers?.Accept === "text/vnd.turbo-stream.html") {
            return Promise.resolve(new Response("", { status: 429 }))
          }
          return fetchNormally(url, options)
        }
      JS
      expect(page).to have_text('Automatic updates have paused', wait: 5)
      expect(page).to have_link('Check progress')
    end
  end
end
