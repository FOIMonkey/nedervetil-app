require 'spec_helper'
require 'integration/alaveteli_dsl'

RSpec.describe 'Publication progress', js: true do
  include ActiveJob::TestHelper
  include_context 'with document OCR off'

  def with_pending_publication
    owner = FactoryBot.create(:user)
    request = FactoryBot.create(:info_request, user: owner)
    files = [
      ['hours.txt', 'text/plain', 'Library opening hours'],
      ['dates.txt', 'text/plain', 'Bank holiday closures']
    ]
    reply = AttachmentFixtures.deliver(request, files)
    reply.get_attachments_for_display.each do |part|
      Disclosures::Creation.new(user: owner, attachment: part,
                                kind: 'released_records').create!
    end

    using_session(login(owner)) do
      visit publish_reply_check_path(url_title: request.url_title,
                                     message_id: reply.id)
      expect(page).to have_text('Waiting to start')
      perform_enqueued_jobs(only: Disclosures::RenderJob)
      click_button 'No, share both'
      expect(page).to have_text('Waiting to start')
      expect(page).to have_current_path(%r{/work/\d+})
      yield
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
