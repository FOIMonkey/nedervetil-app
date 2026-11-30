require 'spec_helper'
require 'integration/alaveteli_dsl'

RSpec.describe 'Publication progress', js: true do
  include ActiveJob::TestHelper
  include_context 'with document OCR off'

  it 'opens progress after submitting and advances to the public receipt' do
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
      perform_enqueued_jobs(only: Disclosures::PublishJob)

      expect(page).to have_text('Now public')
      expect(page).to have_css('.publish-receipt__status', text: 'Public',
                                                           count: 2)
    end
  end
end
