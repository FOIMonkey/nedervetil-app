require 'spec_helper'

RSpec.describe AuthorityGroups::ReleaseReport do
  let(:admin) { FactoryBot.create(:admin_user) }
  let(:body) { FactoryBot.create(:public_body, name: 'Northmoor Council') }
  let(:release) do
    AuthorityGroups::ExternalRelease.create!(
      public_body: body,
      title: 'Staff mobile phone register',
      url: 'https://northmoor.example.invalid/foi/123',
      released_on: Date.new(2026, 4, 15)
    )
  end

  it 'snapshots the linked release title and URL and validates fields' do
    report = described_class.create!(
      external_release: release,
      reason: 'personal_data',
      details: 'Contains an individual employee phone number.'
    )

    expect(report.status).to eq('open')
    expect(report.reported_url).to eq('https://northmoor.example.invalid/foi/123')
    expect(report.reported_title).to eq('Staff mobile phone register')
    expect(report.open?).to be(true)
    expect(report.priority?).to be(false)
  end

  it 'rejects missing details, unknown reasons, bad emails, and bad URLs' do
    report = described_class.new(
      reason: 'not_a_reason',
      details: '   ',
      reporter_email: 'not-an-email',
      reported_url: 'javascript:alert(1)'
    )

    expect(report).not_to be_valid
    expect(report.errors[:reason]).to be_present
    expect(report.errors[:details]).to be_present
    expect(report.errors[:reporter_email]).to be_present
    expect(report.errors[:reported_url]).to be_present
  end

  it 'requires a URL when appealing a hidden listing without a linked release' do
    appeal = described_class.new(
      reason: 'removal_appeal',
      details: 'This disclosure log entry was removed in error.'
    )
    expect(appeal).not_to be_valid
    expect(appeal.errors[:reported_url]).to be_present

    appeal.reported_url = 'https://northmoor.example.invalid/foi/123'
    expect(appeal).to be_valid
  end

  it 'prioritises illegal/harmful reports ahead of older non-urgent reports' do
    older = described_class.create!(
      external_release: release,
      reason: 'broken_link',
      details: 'Returns 404',
      created_at: 2.days.ago
    )
    urgent = described_class.create!(
      external_release: release,
      reason: 'illegal',
      details: 'Unlawful material',
      created_at: 1.hour.ago
    )

    expect(described_class.open.prioritised.to_a).to eq([urgent, older])
    expect(urgent.priority?).to be(true)
  end

  it 'hides the release with a reason and records audit details on resolve_hide!' do
    report = described_class.create!(
      external_release: release,
      reason: 'personal_data',
      details: 'Personal address exposed in PDF.'
    )

    report.resolve_hide!(by: admin, note: 'Confirmed personal address exposed')

    expect(report.reload).to have_attributes(
      status: 'hidden',
      resolved_by: admin,
      resolution_note: 'Confirmed personal address exposed'
    )
    expect(report.resolved_at).to be_present
    expect(release.reload.hidden?).to be(true)
    expect(release.hidden_reason).to eq('Confirmed personal address exposed')
  end

  it 'keeps the release visible and records audit details on resolve_dismiss!' do
    report = described_class.create!(
      external_release: release,
      reason: 'other',
      details: 'Please remove this.'
    )

    report.resolve_dismiss!(by: admin,
                            note: 'Publicly released statistical table')

    expect(report.reload).to have_attributes(
      status: 'dismissed',
      resolved_by: admin,
      resolution_note: 'Publicly released statistical table'
    )
    expect(release.reload.hidden?).to be(false)
  end

  it 'auto-matches a hidden release by url_key and restores it on resolve_restore!' do
    release.hide!(reason: 'Personal data')
    appeal = described_class.create!(
      reason: 'removal_appeal',
      reported_url: release.url,
      details: 'Source file has now been redacted.'
    )

    expect(appeal.matched_release).to eq(release)
    appeal.resolve_restore!(by: admin, note: 'Verified source redaction')

    expect(release.reload.hidden?).to be(false)
    expect(release.hidden_reason).to be_nil
    expect(appeal.reload).to have_attributes(
      external_release: release,
      status: 'restored',
      resolved_by: admin,
      resolution_note: 'Verified source redaction'
    )
  end

  it 'notifies admins by email with URGENT prefix for illegal reports and logs replies' do
    urgent = described_class.create!(
      external_release: release,
      reason: 'illegal',
      details: 'Urgent unlawful content.',
      reporter_email: 'reporter@example.org'
    )

    urgent.notify_admins
    mail = ActionMailer::Base.deliveries.last
    expect(mail.subject).to start_with('[URGENT] Content report')
    expect(mail.reply_to).to eq(['reporter@example.org'])
    expect(mail.body.to_s).to include('Urgent unlawful content.')

    urgent.send_reply!(subject: 'Re: Your report',
                       body: 'We have hidden the listing.',
                       by: admin)
    reply = ActionMailer::Base.deliveries.last
    expect(reply.to).to eq(['reporter@example.org'])
    expect(reply.body.to_s).to include('We have hidden the listing.')
    expect(urgent.reload.replies.last).
      to include('by_name' => admin.name,
                 'subject' => 'Re: Your report',
                 'body' => 'We have hidden the listing.')
  end

  it 'keeps every reply in full, whatever the note holds and after resolving' do
    report = described_class.create!(
      external_release: release,
      reason: 'other',
      details: 'Please check this.',
      reporter_email: 'reporter@example.org'
    )
    long = 'Explanation. ' * 200

    report.send_reply!(subject: 'First', body: long, by: admin)
    report.send_reply!(subject: 'Second', body: 'We removed it.', by: admin)
    report.resolve_dismiss!(by: admin, note: 'n' * described_class::NOTE_MAX)

    expect(report.reload.replies.pluck('subject', 'body')).
      to eq([['First', long.strip], ['Second', 'We removed it.']])
    expect(ActionMailer::Base.deliveries.last(2).map(&:subject)).
      to eq(%w[First Second])
  end

  it 'records no reply when the email cannot be sent' do
    report = described_class.create!(
      external_release: release,
      reason: 'other',
      details: 'Please check this.',
      reporter_email: 'reporter@example.org'
    )
    allow(ContactMailer).to receive(:from_admin_message).
      and_raise(Net::SMTPFatalError.new('refused'))

    expect { report.send_reply!(subject: 'S', body: 'B', by: admin) }.
      to raise_error(Net::SMTPFatalError)
    expect(report.reload.replies).to be_empty
  end

  it 'keeps the first reason and date when a hidden release is hidden again' do
    first = described_class.create!(
      external_release: release, reason: 'personal_data', details: 'Address.'
    )
    travel_to(2.days.ago) do
      first.resolve_hide!(by: admin, note: 'Contains a home address')
    end
    hidden_at = release.reload.hidden_at
    appeal = described_class.create!(
      reason: 'removal_appeal', details: 'Please restore.',
      reported_url: release.url
    )

    appeal.resolve_hide!(by: admin)

    expect(release.reload).
      to have_attributes(hidden_at: hidden_at,
                         hidden_reason: 'Contains a home address')
    expect(appeal.reload.status).to eq('hidden')
  end

  it 'records a reason on a release that was hidden without one' do
    release.update_columns(hidden_at: 2.days.ago)
    report = described_class.create!(
      external_release: release, reason: 'illegal', details: 'Unlawful.'
    )

    report.resolve_hide!(by: admin, note: 'Unlawful content')

    expect(release.reload.hidden_reason).to eq('Unlawful content')
  end
end
