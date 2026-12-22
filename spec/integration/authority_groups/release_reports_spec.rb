require 'spec_helper'

RSpec.describe 'Content and external release reports and admin triage' do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include_context 'with document OCR off'

  let(:admin) { FactoryBot.create(:admin_user) }
  let(:user) do
    FactoryBot.create(:user, email: 'reporter@example.org', trusted: true)
  end
  let(:body) { FactoryBot.create(:public_body, name: 'Alderford Council') }
  let!(:release) do
    AuthorityGroups::ExternalRelease.create!(
      public_body: body,
      title: 'Procurement card spend 2026',
      url: 'https://alderford.example.invalid/foi/card-spend-2026',
      log_url: 'https://alderford.example.invalid/disclosure-log',
      released_on: Date.new(2026, 4, 1)
    )
  end

  def page
    Nokogiri::HTML(response.body)
  end

  def make_published_document(title: 'Staff expenses ledger')
    req = FactoryBot.create(:info_request, user: user, public_body: body)
    doc = delivered_document(req, 'expenses.txt', 'text/plain',
                             "Expenses summary\n")
    publish(doc, by: admin).tap { _1.update!(title: title) }
  end

  describe 'public reporting without login' do
    it 'offers the same urgent option for documents, links and general reports' do
      doc = make_published_document
      targets = [{}, { release_id: release.id }, { document_id: doc.public_id }]
      targets.each do |query|
        get '/report', params: query
        expect(page.at_css('.page-band__summary').text).
          to include('You don’t need an account.', 'harmful to children first')
        option = page.at_css('input[type=radio][value=illegal]')
        expect(option.parent.text.strip).
          to eq('Illegal content or content harmful to children')
      end
    end

    it 'acknowledges the saved report if its email alert fails' do
      allow_any_instance_of(AuthorityGroups::ReleaseReport).
        to receive(:notify_admins).and_raise(IOError, 'private details')
      expect(Rails.logger).to receive(:error).
        with(/\Aform_delivery_failed form=report id=\d+ error=IOError\z/)
      expect do
        post '/report', params: {
          external_release_report: { external_release_id: release.id,
                                     reason: 'illegal', details: 'Check this' }
        }
      end.to change(AuthorityGroups::ReleaseReport, :count).by(1)
      expect(AuthorityGroups::ReleaseReport.sole).to be_open
      expect(response).to have_http_status(:redirect)
      expect(flash[:notice]).to include('report has been recorded')
      expect(release.reload).not_to be_hidden
    end

    it 'explains who sees the report before asking for details' do
      get '/report', params: { release_id: release.id }
      expect(response.headers['Cache-Control']).
        to include('private', 'no-store')
      expect(page.at_css('textarea')['aria-describedby']).
        to eq('report-details-hint')
      expect(page.at_css('.release-report__context').text).
        to include('Reporting a link doesn’t hide it', 'Ask Alderford Council')
      expect(page.at_css('#report-details-hint').text).
        to include('We don’t publish your report')
      expect(page.at_css('input[type=email]')['aria-describedby']).
        to eq('report-email-hint')
    end

    it 'keeps the report and any supplied link out of request logs' do
      filter = ActiveSupport::ParameterFilter.new(
        Rails.application.config.filter_parameters
      )
      fields = { 'details' => 'Sample text',
                 'reported_url' => 'https://example.invalid/sample',
                 'reporter_email' => 'reader@example.invalid' }
      expect(filter.filter('external_release_report' => fields)).
        to eq('external_release_report' => '[FILTERED]')
      %w[reply_subject reply_body resolution_note].each do |key|
        expect(filter.filter(key => 'Sample')).to eq(key => '[FILTERED]')
      end
    end

    it 'renders Turnstile for signed-out visitors, validates it, notifies admins, and honours return_to' do
      allow(Turnstile).to receive_messages(configured?: true,
                                           site_key: 'site-key')
      get '/report',
          params: { release_id: release.id, return_to: '/documents?q=card' }
      expect(response).to have_http_status(:ok)
      expect(response.headers['x-robots-tag']).to eq('noindex, nofollow')
      expect(page.text).to include('Procurement card spend 2026',
                                   'Alderford Council',
                                   'https://alderford.example.invalid/disclosure-log')
      expect(response.headers['Cache-Control']).to eq('private, no-store')
      [release.url, release.log_url].each do |url|
        expect(page.at_css("a[href='#{url}']")['rel'].split).
          to include('noreferrer')
      end
      widget = page.at_css('.cf-turnstile')
      expect(widget).to be_present
      expect(widget['data-sitekey']).to eq('site-key')
      expect(widget['data-action']).to eq('external_release_report')

      allow(Turnstile).to receive(:check).and_return(:failed)
      post '/report', params: {
        external_release_report: {
          external_release_id: release.id,
          reason: 'illegal',
          details: 'Contains unlawful material.'
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(AuthorityGroups::ReleaseReport.count).to eq(0)

      allow(Turnstile).to receive(:check).and_return(:unavailable)
      post '/report', params: {
        external_release_report: {
          external_release_id: release.id,
          reason: 'illegal',
          details: 'Contains unlawful material.'
        }
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.text).to include("can't check this form")
      expect(AuthorityGroups::ReleaseReport.count).to eq(0)

      expect(Turnstile).to receive(:check).
        with(anything, hash_including(action: 'external_release_report')).
        and_return(:passed)
      post '/report', params: {
        return_to: '/documents?q=card',
        external_release_report: {
          external_release_id: release.id,
          reason: 'illegal',
          details: 'Contains unlawful material.',
          reporter_email: 'anon@example.org'
        }
      }
      expect(response).to redirect_to('/documents?q=card')
      report = AuthorityGroups::ReleaseReport.last
      expect(report).to have_attributes(
        external_release_id: release.id,
        reason: 'illegal',
        details: 'Contains unlawful material.',
        reporter_email: 'anon@example.org',
        reported_url: release.url,
        reported_title: release.title,
        status: 'open'
      )
      mail = ActionMailer::Base.deliveries.last
      expect(mail.subject).to start_with('[URGENT] Content report')
      expect(mail.subject).to include("##{report.id}")
      expect(mail.subject).not_to include(release.title)
      expect(mail.body.decoded).to include(
        'Reason: Illegal content or content harmful to children'
      )
    end

    it 'ignores unsafe external return_to values' do
      allow(Turnstile).to receive(:check).and_return(:passed)
      post '/report', params: {
        return_to: '//evil.example/phish',
        external_release_report: {
          external_release_id: release.id,
          reason: 'broken_link',
          details: 'Returns 404.'
        }
      }
      expect(response).to redirect_to('/releases')
    end

    it 'ignores a return_to that a browser would read as another site' do
      ['/\\evil.example/phish', "/\t/evil.example/phish"].each do |value|
        get '/report', params: { release_id: release.id, return_to: value }
        expect(page.css('.page-band__back a').pluck('href')).
          not_to include(value)
      end

      allow(Turnstile).to receive(:check).and_return(:passed)
      post '/report', params: {
        return_to: '/\\evil.example/phish',
        external_release_report: {
          external_release_id: release.id,
          reason: 'broken_link',
          details: 'Returns 404.'
        }
      }
      expect(response).to redirect_to('/releases')
    end

    it 'keeps what a report was about when it stopped being public first' do
      doc = make_published_document
      allow(Turnstile).to receive(:check).and_return(:passed)
      release.hide!(reason: 'First report')
      Disclosures::Publication.new(doc, user: admin).
        withdraw!(reason: 'First report')

      post '/report', params: {
        external_release_report: {
          external_release_id: release.id,
          reason: 'illegal',
          details: 'Second person reporting the same link.'
        }
      }
      expect(AuthorityGroups::ReleaseReport.last).to have_attributes(
        external_release_id: nil,
        reported_url: release.url,
        reported_title: 'Procurement card spend 2026'
      )

      post '/report', params: {
        external_release_report: {
          document_id: doc.public_id,
          reason: 'illegal',
          details: 'Second person reporting the same document.'
        }
      }
      expect(AuthorityGroups::ReleaseReport.last).to have_attributes(
        disclosure_document_id: nil,
        reported_url: "http://www.example.com/documents/#{doc.public_id}",
        reported_title: 'Staff expenses ledger'
      )
    end

    it 'does not show a hidden release back when its report fails to save' do
      release.hide!(reason: 'Personal data')
      allow(Turnstile).to receive(:check).and_return(:passed)

      post '/report', params: {
        external_release_report: {
          external_release_id: release.id, reason: 'other', details: ''
        }
      }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).not_to include('Procurement card spend 2026')
      expect(response.body).not_to include('card-spend-2026')
    end

    it 'refuses a reason that is not offered for a document' do
      doc = make_published_document
      allow(Turnstile).to receive(:check).and_return(:passed)

      post '/report', params: {
        external_release_report: {
          document_id: doc.public_id,
          reason: 'removal_appeal',
          details: 'Not a document reason.'
        }
      }

      expect(response).to have_http_status(:unprocessable_content)
      expect(AuthorityGroups::ReleaseReport.count).to eq(0)
    end

    it 'rate-limits repeated GET requests to the report form' do
      20.times { get '/report', params: { release_id: release.id } }
      expect(response).to have_http_status(:ok)

      get '/report', params: { release_id: release.id }
      expect(response).to have_http_status(:too_many_requests)
    end

    it 'silently drops submissions that fill the honeypot' do
      allow(Turnstile).to receive(:check).and_return(:passed)
      post '/report', params: {
        external_release_report: {
          external_release_id: release.id,
          reason: 'broken_link',
          details: 'Spam bot',
          website: 'https://spam.example.invalid'
        }
      }
      expect(response).to redirect_to('/releases')
      expect(AuthorityGroups::ReleaseReport.count).to eq(0)
    end

    it 'does not reveal or attach a hidden release by release_id' do
      release.hide!(reason: 'Personal data')

      get '/report', params: { release_id: release.id }
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('Procurement card spend 2026')

      allow(Turnstile).to receive(:check).and_return(:passed)
      post '/report', params: {
        external_release_report: {
          external_release_id: release.id,
          reason: 'other',
          details: 'General inquiry about search.'
        }
      }
      expect(AuthorityGroups::ReleaseReport.last.external_release_id).to be_nil
    end

    it 'lets visitors report a published document from its page without revealing drafts' do
      doc = make_published_document
      draft_req = FactoryBot.create(:info_request, user: user,
                                                   public_body: body)
      draft = delivered_document(draft_req, 'secret.txt', 'text/plain',
                                 "Draft body\n")
      draft.update!(title: 'Unpublished secret draft')

      get "/documents/#{doc.public_id}"
      expect(response).to have_http_status(:ok)
      form = page.at_css('.document-report form.release-report-form')
      expect(form['action']).to eq('/report')
      expect(form.at_css('input[name="document_id"]')['value']).
        to eq(doc.public_id)

      # Draft document_id must not be revealed.
      get '/report', params: { document_id: draft.public_id }
      expect(response.body).not_to include('Unpublished secret draft')

      get '/report', params: { document_id: doc.public_id }
      expect(response).to have_http_status(:ok)
      expect(page.text).to include('Staff expenses ledger', 'Alderford Council',
                                   'Reporting a document doesn’t remove it')

      allow(Turnstile).to receive(:check).and_return(:passed)
      post '/report', params: {
        external_release_report: {
          document_id: doc.public_id,
          reason: 'personal_data',
          details: 'Contains an unredacted home address on page 1.'
        }
      }
      expect(response).to redirect_to("/documents/#{doc.public_id}")
      report = AuthorityGroups::ReleaseReport.last
      expect(report).to have_attributes(
        disclosure_document_id: doc.id,
        reason: 'personal_data',
        reported_title: 'Staff expenses ledger',
        status: 'open'
      )
    end

    it 'asks for the original link without making people pick a reason twice' do
      get '/report', params: { reason: 'removal_appeal' }
      expect(page.at_css('#content h1').text).to eq('Appeal a removal')
      expect(page.at_css('input[type=radio]')).to be_nil
      expect(page.at_css('#external_release_report_reason')['value']).
        to eq('removal_appeal')
      expect(page.at_css('#external_release_report_reported_url[required]')).
        to be_present
      expect(page.at_css('#report-link-hint a')['href']).
        to eq(help_contact_path)
      expect(page.at_css('.form_button input')['value']).to eq('Send appeal')
    end

    it 'links errors to labelled fields and keeps the reason and text' do
      allow(Turnstile).to receive(:check).and_return(:passed)
      post '/report', params: {
        external_release_report: { reason: 'removal_appeal',
                                   details: 'Please review',
                                   reporter_email: 'x' }
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css('textarea').text.strip).to eq('Please review')
      expect(page.at_css('#external_release_report_reason')['value']).
        to eq('removal_appeal')
      expect(page.at_css('#errorExplanation').text).
        to include('document or disclosure log entry')
      expect(page.css('#errorExplanation a').size).to eq(2)
      page.css('#errorExplanation a').each do |link|
        field = page.at_css(link['href'])
        expect(field['aria-invalid']).to eq('true')
        expect(field['aria-describedby']).to include('errorExplanation')
        expect(page.at_css("label[for='#{field['id']}']")).to be_present
      end
    end

    it 'points to the first radio button if a reason is missing' do
      allow(Turnstile).to receive(:check).and_return(:passed)
      post '/report', params: { external_release_report: { details: 'Check' } }
      expect(response).to have_http_status(:unprocessable_content)
      href = page.at_css('#errorExplanation a')['href']
      expect(page.at_css(href)['type']).to eq('radio')
    end

    it 'asks for a public link rather than accepting sign-in details' do
      allow(Turnstile).to receive(:check).and_return(:passed)
      expect do
        post '/report', params: {
          external_release_report: {
            reason: 'removal_appeal', details: 'Incorrect decision',
            reported_url: 'https://reader@example.org/documents/test'
          }
        }
      end.not_to change(AuthorityGroups::ReleaseReport, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css('#errorExplanation').text).
        to include('without a username or password')
    end

    it 'accepts an appeal for a withdrawn document without republishing it' do
      doc = make_published_document
      Disclosures::Publication.new(doc, user: admin).withdraw!(reason: 'Review')
      allow(Turnstile).to receive(:check).and_return(:passed)
      url = disclosure_document_url(doc)
      post '/report', params: {
        external_release_report: { reason: 'removal_appeal', reported_url: url,
                                   details: 'Please review this document' }
      }
      expect(response).to redirect_to('/releases')
      expect(flash[:notice]).to include('received your appeal')
      report = AuthorityGroups::ReleaseReport.last
      expect(report).to have_attributes(
        status: 'open', reported_url: url, reported_title: nil
      )
      expect(doc.reload).to be_withdrawn
    end

    it 'accepts removal appeals for hidden listings without a release_id' do
      allow(Turnstile).to receive(:check).and_return(:passed)
      post '/report', params: {
        external_release_report: {
          reason: 'removal_appeal',
          reported_url: 'https://alderford.example.invalid/foi/card-spend-2026',
          details: 'We redacted the personal data at source; please restore.'
        }
      }
      expect(response).to redirect_to('/releases')
      report = AuthorityGroups::ReleaseReport.last
      expect(report).to have_attributes(
        external_release_id: nil,
        reason: 'removal_appeal',
        reported_url: 'https://alderford.example.invalid/foi/card-spend-2026',
        status: 'open'
      )
    end

    it 'skips Turnstile and pre-fills email for signed-in users' do
      allow(Turnstile).to receive_messages(configured?: true,
                                           site_key: 'site-key')
      sign_in(user)
      get '/report', params: { release_id: release.id }
      expect(page.at_css('.cf-turnstile')).to be_nil
      email_input =
        page.at_css('input[name="external_release_report[reporter_email]"]')
      expect(email_input['value']).to eq('reporter@example.org')

      expect(Turnstile).not_to receive(:check)
      post '/report', params: {
        external_release_report: {
          external_release_id: release.id,
          reason: 'broken_link',
          details: 'Link returns 404.',
          reporter_email: 'reporter@example.org'
        }
      }
      expect(response).to redirect_to('/releases')
      expect(AuthorityGroups::ReleaseReport.count).to eq(1)
    end
  end

  describe 'admin triage and access control' do
    let!(:other_report) do
      AuthorityGroups::ReleaseReport.create!(
        external_release: release,
        reason: 'broken_link',
        details: 'Returns 404',
        created_at: 2.days.ago
      )
    end
    let!(:urgent_report) do
      AuthorityGroups::ReleaseReport.create!(
        external_release: release,
        reason: 'illegal',
        details: 'Urgent unlawful content report',
        reporter_email: 'alert@example.org',
        created_at: 1.hour.ago
      )
    end

    it 'blocks non-admin visitors from all admin report endpoints' do
      allow(AlaveteliConfiguration).to receive(:skip_admin_auth).
        and_return(false)
      sign_in(user)

      get admin_external_release_reports_path
      expect(response).not_to have_http_status(:ok)

      get admin_external_release_report_path(urgent_report)
      expect(response).not_to have_http_status(:ok)

      post hide_release_admin_external_release_report_path(urgent_report)
      expect(release.reload.hidden?).to be(false)

      post restore_release_admin_external_release_report_path(urgent_report)
      expect(urgent_report.reload.open?).to be(true)

      post record_restoration_admin_external_release_report_path(urgent_report)
      expect(response).not_to have_http_status(:ok)
      expect(urgent_report.reload.open?).to be(true)

      post dismiss_admin_external_release_report_path(urgent_report)
      expect(urgent_report.reload.open?).to be(true)

      post reply_admin_external_release_report_path(urgent_report),
           params: { reply_body: 'Hi' }
      expect(response).not_to have_http_status(:ok)
    end

    it 'surfaces open and urgent reports on Today and orders illegal reports first' do
      sign_in(admin)
      get '/admin'
      expect(page.text).to include('2 content or release reports need review',
                                   '1 urgent')

      get admin_external_release_reports_path
      expect(response).to have_http_status(:ok)
      expect(page.at_css('.alert-error').text).
        to include('1 open report marked as urgent')
      rows = page.css('tbody tr')
      expect(rows.first.text).
        to include('Illegal content or content harmful to children')
      expect(rows.last.text).to include('Broken or wrong link')
    end

    it 'keeps an unsent admin reply without recording an email as sent' do
      sign_in(admin)
      allow(ContactMailer).to receive(:from_admin_message).
        and_raise(IOError, 'Private provider message')
      expect(Rails.logger).to receive(:error).
        with("form_delivery_failed form=report_reply id=#{urgent_report.id} " \
             'error=IOError')
      post reply_admin_external_release_report_path(urgent_report),
           params: { reply_subject: 'About your report',
                     reply_body: 'Please tell us which page.' }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.text).to include('Check whether the reply went out')
      expect(response.body).not_to include('Private provider message')
      expect(page.at_css('#reply_subject')['value']).to eq('About your report')
      expect(page.at_css('#reply_body').text.strip).
        to eq('Please tell us which page.')
      expect(page.text).not_to include('Replies sent')
      expect(urgent_report.reload.replies).to be_empty
    end

    it 'does not record or send a reply with an encoded header' do
      sign_in(admin)
      post reply_admin_external_release_report_path(urgent_report),
           params: { reply_subject: '=?UTF-8?Q?Report=0Atext?=',
                     reply_body: 'Thanks for letting us know.' }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css('#reply_body').text.strip).
        to eq('Thanks for letting us know.')
      expect(urgent_report.reload.replies).to be_empty
      expect(ActionMailer::Base.deliveries).to be_empty
    end

    def appeal_at(url)
      AuthorityGroups::ReleaseReport.create!(
        reason: 'removal_appeal', details: 'Review the decision',
        reported_url: url
      )
    end

    it 'finds the original report from a reader or download link' do
      doc = make_published_document
      original = AuthorityGroups::ReleaseReport.create!(
        disclosure_document: doc, reason: 'other', details: 'Please review',
        reported_url: disclosure_document_url(doc)
      )
      original.resolve_hide!(by: admin)
      sign_in(admin)
      https!
      [disclosure_document_url(doc, view: 'text'),
       disclosure_document_url(doc, protocol: 'http'),
       "#{disclosure_document_url(doc)}/",
       disclosure_document_download_url(doc)].each do |url|
        appeal = appeal_at(url)
        get admin_external_release_report_path(appeal)
        link = admin_external_release_report_path(original)
        expect(page.at_css("a[href='#{link}']")).to be_present, url
        expect(page.text).to include('Document matched by link')
        expect(appeal.reload.disclosure_document_id).to be_nil
      end
      expect(doc.reload).to be_withdrawn
    end

    it 'shows earlier reports on a matched release even if the link changed' do
      other_report.update_column(:reported_url, "#{release.url}?old=1")
      sign_in(admin)
      get admin_external_release_report_path(appeal_at(release.url))
      link = admin_external_release_report_path(other_report)
      expect(page.at_css("a[href='#{link}']")).to be_present
    end

    it 'separates the document review from recording a restoration' do
      doc = make_published_document
      Disclosures::Publication.new(doc, user: admin).withdraw!(reason: 'Review')
      sign_in(admin)
      appeal = appeal_at(disclosure_document_url(doc, from: 'search'))
      path = record_restoration_admin_external_release_report_path(appeal)

      get admin_external_release_report_path(appeal)
      management = admin_disclosure_manage_document_path(doc)
      expect(page.at_css("a[href='#{management}']")).to be_present
      expect(page.at_css("form[action='#{path}']")).to be_nil
      post path
      expect(appeal.reload).to be_open
      expect(doc.reload).to be_withdrawn

      travel 1.minute do
        publish(doc, by: admin)
        get admin_external_release_report_path(appeal)
        expect(page.at_css("form[action='#{path}']")).to be_present
        expect { post path, params: { resolution_note: 'Reviewed' } }.
          not_to(change { doc.reload.updated_at })
        expect(appeal.reload).to have_attributes(
          status: 'restored', disclosure_document: doc,
          resolved_by: admin, resolution_note: 'Reviewed'
        )
      end
    end

    it 'rechecks publication and ignores unrelated links and document IDs' do
      doc = make_published_document
      sign_in(admin)
      path = disclosure_document_path(doc)
      ["https://example.org#{path}", "http://#{host}:8443#{path}",
       "#{disclosure_document_url(doc)}/edit",
       "#{disclosure_document_url(doc)}/download/other",
       "http://#{host}/unrelated/#{doc.public_id}"].each do |url|
        appeal = appeal_at(url)
        get admin_external_release_report_path(appeal)
        expect(page.text).
          not_to include('Document matched by link'), appeal.reported_url
        post record_restoration_admin_external_release_report_path(appeal),
             params: { document_id: doc.id }
        expect(appeal.reload).to be_open
      end
      appeal = appeal_at(disclosure_document_url(doc))
      post record_restoration_admin_external_release_report_path(appeal)
      expect(appeal.reload).to be_open
    end

    it 'withdraws a reported published document in one click from admin triage' do
      doc = make_published_document
      doc_report = AuthorityGroups::ReleaseReport.create!(
        disclosure_document: doc,
        reason: 'personal_data',
        details: 'Unredacted home address.',
        reported_url: "http://test.host/documents/#{doc.public_id}"
      )

      sign_in(admin)
      get admin_external_release_report_path(doc_report)
      expect(response).to have_http_status(:ok)
      expect(page.text).to include('Staff expenses ledger')
      expect(page.at_css('input[value="Withdraw document & resolve"]')).
        to be_present

      post hide_release_admin_external_release_report_path(doc_report),
           params: { resolution_note: 'Withdrawn due to personal address' }
      expect(response).to redirect_to(admin_external_release_reports_path)
      expect(doc.reload.withdrawn?).to be(true)
      expect(doc.withdrawal_reason).to eq('Withdrawn due to personal address')
      expect(doc.withdrawn_by).to eq(admin)
      expect(doc.foi_attachment.reload.prominence).to eq('requester_only')
      expect(doc.pages).to be_empty
      expect(doc.events.where(action: 'withdrawn').count).to eq(1)
      expect(doc_report.reload).
        to have_attributes(status: 'hidden', resolved_by: admin)

      get "/documents/#{doc.public_id}"
      expect(response).to have_http_status(:gone)
    end

    it 'withdraws a reported document that is published but not public' do
      doc = make_published_document
      doc_report = AuthorityGroups::ReleaseReport.create!(
        disclosure_document: doc,
        reason: 'illegal',
        details: 'Unlawful content.'
      )
      doc.foi_attachment.make_requester_only!

      sign_in(admin)
      get admin_external_release_report_path(doc_report)
      expect(page.at_css('input[value="Withdraw document & resolve"]')).
        to be_present
      post hide_release_admin_external_release_report_path(doc_report)

      expect(doc.reload.withdrawn?).to be(true)
      expect(doc.withdrawal_reason).
        to eq('Illegal content or content harmful to children')
      expect(doc_report.reload.status).to eq('hidden')
    end

    it 'lets admins inspect escaped keywords before editing a reported link' do
      sign_in(admin)
      release.update!(keywords: 'expenses <marker>')
      [admin_external_release_report_path(urgent_report),
       edit_admin_external_release_path(release)].each do |path|
        get path
        expect(response).to have_http_status(:ok)
        expect(page.text).to include('Search keywords', 'expenses <marker>')
        expect(page.at_css('marker')).to be_nil
        expect(page.at_css('input[name*="keywords"]')).to be_nil
      end
    end

    it 'hides a release, persists hiding across re-import, restores on appeal, and sends replies' do
      sign_in(admin)
      get admin_external_release_report_path(urgent_report)
      expect(response).to have_http_status(:ok)
      expect(page.text).to include('Urgent unlawful content report',
                                   'Other reports for this item')

      post hide_release_admin_external_release_report_path(urgent_report),
           params: { resolution_note: 'Removed under OSA review' }
      expect(response).to redirect_to(admin_external_release_reports_path)

      expect(release.reload.hidden?).to be(true)
      expect(release.hidden_reason).to eq('Removed under OSA review')
      expect(urgent_report.reload).to have_attributes(
        status: 'hidden',
        resolved_by: admin,
        resolution_note: 'Removed under OSA review'
      )

      # Re-importing the same link never unhides it.
      csv = "body,title,url,date\n" \
            "#{body.url_name},Procurement card spend updated," \
            "#{release.url},2026-04-01\n"
      import = AuthorityGroups::ReleaseImport.create!(
        user: admin, filename: 'reimport.csv', csv: csv
      )
      import.apply!
      expect(release.reload.title).to eq('Procurement card spend updated')
      expect(release.hidden?).to be(true)
      expect(SiteSearch.new('procurement').releases.items).to be_empty

      # Admin can email a reply to the reporter and have it logged.
      post reply_admin_external_release_report_path(urgent_report),
           params: { reply_subject: 'Update on your report',
                     reply_body: 'We have removed this link.' }
      expect(response).
        to redirect_to(admin_external_release_report_path(urgent_report))
      expect(ActionMailer::Base.deliveries.last.to).to eq(['alert@example.org'])
      expect(urgent_report.reload.replies.last).
        to include('subject' => 'Update on your report',
                   'body' => 'We have removed this link.')
      get admin_external_release_report_path(urgent_report)
      expect(page.text).to include('Replies sent', 'We have removed this link.')

      # Hidden release disappears from public search.
      get '/releases', params: { q: 'procurement' }
      expect(response.body).not_to include('Procurement card spend 2026')

      # Removal appeal by URL auto-matches the hidden release and restores it.
      appeal = AuthorityGroups::ReleaseReport.create!(
        reason: 'removal_appeal',
        reported_url: release.url,
        details: 'Source PDF updated and redacted.'
      )
      get admin_external_release_report_path(appeal)
      expect(page.text).to include('Matched by URL')
      expect(page.at_css('input[value="Restore (unhide) release & resolve"]')).
        to be_present
      post restore_release_admin_external_release_report_path(appeal),
           params: { resolution_note: 'Verified redaction at source' }
      expect(release.reload.hidden?).to be(false)
      expect(release.hidden_reason).to be_nil
      expect(appeal.reload.status).to eq('restored')

      # Re-resolving an already-resolved report is refused safely.
      post dismiss_admin_external_release_report_path(urgent_report),
           params: { resolution_note: 'Too late' }
      expect(response).
        to redirect_to(admin_external_release_report_path(urgent_report))
      expect(urgent_report.reload.status).to eq('hidden')
    end

    it 'dismisses a report without hiding the release' do
      sign_in(admin)
      post dismiss_admin_external_release_report_path(other_report),
           params: { resolution_note: 'Link checked and opens normally' }
      expect(response).to redirect_to(admin_external_release_reports_path)
      expect(other_report.reload).to have_attributes(
        status: 'dismissed',
        resolved_by: admin,
        resolution_note: 'Link checked and opens normally'
      )
      expect(release.reload.hidden?).to be(false)
    end

    it 'escapes HTML in report details, notes, and replies on the admin page' do
      html_report = AuthorityGroups::ReleaseReport.create!(
        external_release: release,
        reason: 'other',
        details: 'Look <img src="https://evil.example/pixel.png"> ' \
                 '<a href="https://evil.example/phish">click</a>',
        reporter_email: 'reporter@example.org'
      )

      sign_in(admin)
      post reply_admin_external_release_report_path(html_report),
           params: { reply_body: 'Checked <img src="https://evil.example/2">' }
      post dismiss_admin_external_release_report_path(html_report),
           params: {
             resolution_note: 'Note <a href="https://evil.example">x</a>'
           }

      get admin_external_release_report_path(html_report)
      expect(response).to have_http_status(:ok)
      expect(page.css('.well img')).to be_empty
      expect(page.css('a[href*="evil.example"]')).to be_empty
      expect(page.text).to include(
        '<img src="https://evil.example/pixel.png">',
        '<img src="https://evil.example/2">',
        '<a href="https://evil.example">x</a>'
      )
    end
  end
end
