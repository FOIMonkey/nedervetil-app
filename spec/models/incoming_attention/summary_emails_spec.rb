require 'spec_helper'

RSpec.describe 'Summary emails' do
  include_context 'with incoming attention off'
  let(:user) { FactoryBot.create(:pro_user, trusted: true) }

  def authority(name)
    FactoryBot.create(:public_body, name: name, short_name: '')
  end

  def response_notice(body_name, files: 0)
    request = FactoryBot.create(:info_request,
                                user: user,
                                public_body: authority(body_name))
    message = FactoryBot.create(:incoming_message, info_request: request)
    files.times {
      FactoryBot.create(:pdf_attachment, incoming_message: message)
    }
    event = request.log_event('response', incoming_message_id: message.id)
    FactoryBot.create(:daily_notification, user: user,
                                           info_request_event: event)
  end

  def late_notice(body)
    request = FactoryBot.create(:info_request, user: user, public_body: body)
    event = request.log_event('overdue', {})
    FactoryBot.create(:daily_notification, user: user,
                                           info_request_event: event)
  end

  describe IncomingAttention::Summary do
    it 'names a single reply or a single reminder in the subject' do
      expect(described_class.new(user,
                                 [response_notice('Fife Council')]).subject).
        to eq('Fife Council replied')
      late = late_notice(authority('Home Office'))
      expect(described_class.new(user, [late]).subject).
        to eq('Reminder about Home Office')
      long = 'Northumbria Police and Crime Commissioner'
      expect(described_class.new(user, [response_notice(long)]).subject).
        to eq('1 reply')
    end

    it 'keeps authority names as plain text' do
      first = "Tom & Jerry's <b>"
      one = described_class.new(user, [response_notice(first)])
      expect(one.subject).to eq("#{first} replied")
      expect(one.subject).not_to be_html_safe
      late = described_class.new(user, [late_notice(authority('A <i> & B'))])
      expect(late.subject).to eq('Reminder about A <i> & B')
      expect(late.subject).not_to be_html_safe

      two = described_class.new(
        user, [response_notice("Bob's & Co"), response_notice('C & D')]
      )
      expect(two.subject).not_to be_html_safe
      expect(two.needs.first.line).to eq("Bob's & Co · Replied")
      expect(two.needs.first.line).not_to be_html_safe
    end

    it 'counts distinct requests even when the authority is the same' do
      body = authority('Home Office')
      first = late_notice(body)
      second = late_notice(body)
      summary = described_class.new(user, [first, first, second])
      expect(summary.subject).to eq('2 reminders')
    end

    it 'counts replies and reminders and dates each reminder' do
      rows = [response_notice('Fife Council', files: 2),
              response_notice('Leeds City Council'),
              response_notice('Kent County Council'),
              late_notice(authority('Home Office'))]
      summary = described_class.new(user, rows)
      expect(summary.subject).to eq('3 replies · 1 reminder')
      fife = summary.needs.find { |row| row.line.start_with?('Fife Council') }
      expect(fife.line).to eq('Fife Council · Replied · 2 files')
      expect(summary.needs.map(&:line)).
        to include(a_string_starting_with('Home Office · Reply expected by '))
      expect(summary.also).to be_empty
    end
  end

  describe 'the email' do
    it 'lists each request once and links to email settings' do
      rows = [response_notice('Fife Council'),
              late_notice(authority('Home Office'))]
      mail = NotificationMailer.daily_summary(user, rows).message
      expect(mail.subject).to eq('1 reply · 1 reminder')
      lines = mail.body.decoded.lines.map(&:strip).reject(&:empty?)
      expect(lines.first).to eq('To review')
      expect(lines.grep(/Fife Council/)).to eq(['Fife Council · Replied'])
      expect(lines.last(2)).
        to eq(['Email settings', 'http://test.host/profile/emails'])
      expect(mail.body.decoded).
        not_to include('published',
                       'update the status',
                       "the #{AlaveteliConfiguration.site_name} team")
    end
  end
end
