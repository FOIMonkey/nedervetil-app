require 'spec_helper'

RSpec.describe 'Spreadsheet publishing and review flow', type: :request do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include_context 'with document OCR off'

  let(:xlsx_type) do
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
  end
  let(:owner) { FactoryBot.create(:user, name: 'Rowan Requester') }
  let(:admin) { FactoryBot.create(:admin_user) }
  let(:info_request) do
    FactoryBot.create(:info_request, user: owner, title: 'Fleet spend 2025')
  end

  def deliver_spreadsheet(name, bytes, analyzed: true)
    message = AttachmentFixtures.deliver(
      info_request, [[name, xlsx_type, bytes]]
    )
    attachment = message.foi_attachments.find { |part| part.filename == name }
    read_by_analyzer(attachment) if analyzed
    attachment
  end

  def make_document(attachment)
    document_from_attachment(attachment, by: owner)
  end

  it 'publishes a clean workbook above OfficePackage::MAX_TOTAL without holding' do
    bytes = OfficeFixtures.workbook(
      sheets: {
        'xl/worksheets/sheet1.xml' =>
          OfficeFixtures.sheet_xml([%w[Depot Spend], %w[North 1200]])
      }
    )
    attachment = deliver_spreadsheet('brady.xlsx', bytes)
    document = make_document(attachment)
    stub_const('OfficePackage::MAX_TOTAL', 100)

    result = Disclosures::RequesterPublication.publish!(document, user: owner)

    expect(result).to eq(:published)
    expect(document.reload).to be_listed
    expect(document.render_notes['no_preview']).to eq('too_large')
    expect(document.hidden_content).
      to include('This spreadsheet is too large to show as a table here; ' \
                 'it is available to download.')
  end

  it 'publishes a workbook with conditional formatting without blocking' do
    cf_sheet = OfficeFixtures.sheet_xml(
      [%w[Depot Status], %w[North Green]],
      extra: '<conditionalFormatting sqref="B2"><cfRule type="cellIs" ' \
             'operator="equal" priority="1"><formula>"Green"</formula>' \
             '</cfRule></conditionalFormatting>'
    )
    bytes = OfficeFixtures.workbook(
      sheets: { 'xl/worksheets/sheet1.xml' => cf_sheet }
    )
    attachment = deliver_spreadsheet('rag.xlsx', bytes)
    document = make_document(attachment)

    result = Disclosures::RequesterPublication.publish!(document, user: owner)

    expect(result).to eq(:published)
    expect(document.reload).to be_listed
    expect(document.render_notes['no_preview']).to eq('conditional_formatting')
    expect(document.hidden_content).
      to include('This spreadsheet uses conditional formatting, so no table ' \
                 'preview is shown here.')
  end

  it 'does not ask an admin to review a held spreadsheet a second time after release' do
    bytes = OfficeFixtures.workbook(
      sheets: {
        'xl/worksheets/sheet1.xml' => OfficeFixtures.sheet_xml(
          [%w[Depot Spend], %w[North 100], %w[Hidden 200]],
          hidden_rows: [3]
        )
      }
    )
    attachment = deliver_spreadsheet('held.xlsx', bytes, analyzed: false)
    FoiAttachment::SpreadsheetHold.new(attachment.file_blob,
                                       hidden_rows: 10).run
    attachment.file_blob.update!(
      metadata: attachment.file_blob.metadata.merge(
        'analyzed' => true,
        'excel' => { 'hidden_rows' => 10, 'pivot_cache' => 0 }
      )
    )
    expect(FoiAttachment::SpreadsheetHold.held?(attachment.reload)).to be(true)

    sign_in(admin)
    get edit_admin_foi_attachment_path(attachment)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('Spreadsheet check')
    expect(response.body).to include('Hidden rows: 10')

    revision = FoiAttachment::SpreadsheetHold.file_revision_key(attachment)
    patch admin_foi_attachment_prominence_path(attachment),
          params: { reviewed_file_revision: revision,
                    foi_attachment: { prominence: 'requester_only',
                                      prominence_reason: '' } }
    expect(response).to redirect_to(edit_admin_foi_attachment_path(attachment))
    expect(FoiAttachment::SpreadsheetHold.reviewed?(attachment.reload)).
      to be(true)

    get edit_admin_foi_attachment_path(attachment)
    expect(response.body).to include('Reviewed and released for this file.')

    document = make_document(attachment)
    result = Disclosures::RequesterPublication.publish!(document, user: owner)

    expect(result).to eq(:published)
    expect(document.reload).to be_listed

    # In-place rewrite of blob bytes invalidates the review automatically.
    attachment.store_file!(
      OfficeFixtures.workbook(
        sheets: { 'xl/worksheets/sheet1.xml' =>
                    OfficeFixtures.sheet_xml([%w[Changed Data]]) }
      )
    )
    expect(FoiAttachment::SpreadsheetHold.reviewed?(attachment.reload)).
      to be(false)

    patch admin_foi_attachment_prominence_path(attachment),
          params: { foi_attachment: { prominence: 'hidden',
                                      prominence_reason: 'Withdrawn' } }
    expect(attachment.reload.spreadsheet_reviewed_revision).to be_nil
  end

  it 'sends unreviewed hidden rows to admin review once, and lets an admin publish' do
    bytes = OfficeFixtures.workbook(
      sheets: {
        'xl/worksheets/sheet1.xml' => OfficeFixtures.sheet_xml(
          [%w[Depot Spend], %w[North 100], %w[InternalNote 200]],
          hidden_rows: [3]
        )
      }
    )
    attachment = deliver_spreadsheet('three_hidden.xlsx', bytes)
    document = make_document(attachment)

    result = Disclosures::RequesterPublication.publish!(document, user: owner)
    expect(result).to eq(:review)
    expect(Disclosures::ReviewSubmission.pending?(document.reload)).to be(true)
    expect(Disclosures::ReviewSubmission.findings(document)).
      to include(a_string_including('hidden row'))

    sign_in(admin)
    get admin_disclosure_manage_document_path(document)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('File checks')
    expect(response.body).to include('hidden row')

    expect(Disclosures::Publication.new(document, user: admin).publish!).
      to be(true)
    expect(document.reload).to be_listed
  end

  it 'sends a corrupt workbook to admin review for a requester, and still lets an admin publish' do
    bytes = OfficeFixtures.workbook(
      sheets: { 'xl/worksheets/sheet1.xml' => '<worksheet><broken>' }
    )
    attachment = deliver_spreadsheet('broken.xlsx', bytes)
    document = make_document(attachment)

    result = Disclosures::RequesterPublication.publish!(document, user: owner)
    expect(result).to eq(:review)
    expect(Disclosures::ReviewSubmission.pending?(document.reload)).to be(true)

    expect(Disclosures::Publication.new(document, user: admin).publish!).
      to be(true)
    expect(document.reload).to be_listed
    expect(document.render_notes['no_preview']).to eq('unreadable')
  end

  it 'does not scan spreadsheet cells for the requester’s own name' do
    bytes = OfficeFixtures.workbook(
      sheets: {
        'xl/worksheets/sheet1.xml' =>
          OfficeFixtures.sheet_xml([['Name'], ['Rowan Requester']])
      }
    )
    attachment = deliver_spreadsheet('names.xlsx', bytes)
    document = make_document(attachment)
    Disclosures::RequesterPublication.publish!(document, user: owner)

    expect(Disclosures::Checks.personal(document.reload)).to be_empty
  end

  it 'keeps email and censor-rule privacy checks when preview is skipped' do
    cf_sheet = OfficeFixtures.sheet_xml(
      [%w[Depot Contact], ['North', 'person@example.org']],
      extra: '<conditionalFormatting sqref="B2"><cfRule type="cellIs" ' \
             'operator="equal" priority="1"><formula>"x"</formula>' \
             '</cfRule></conditionalFormatting>'
    )
    bytes = OfficeFixtures.workbook(
      sheets: { 'xl/worksheets/sheet1.xml' => cf_sheet }
    )
    attachment = deliver_spreadsheet('rag_email.xlsx', bytes)
    document = make_document(attachment)

    result = Disclosures::RequesterPublication.publish!(document, user: owner)
    expect(result).to eq(:review)
  end

  it 'holds numeric-only hidden rows on small spreadsheets for admin review' do
    numeric_sheet = "#{OfficeFixtures::DECLARATION}" \
                    "<worksheet #{OfficeFixtures::X}><sheetData>" \
                    '<row r="1"><c r="A1" t="inlineStr"><is><t>Salary</t>' \
                    '</is></c></row>' \
                    '<row r="2" hidden="1"><c r="A2"><v>55000</v></c></row>' \
                    '</sheetData></worksheet>'
    bytes = OfficeFixtures.workbook(
      sheets: { 'xl/worksheets/sheet1.xml' => numeric_sheet }
    )
    attachment = deliver_spreadsheet('salaries.xlsx', bytes)
    document = make_document(attachment)

    result = Disclosures::RequesterPublication.publish!(document, user: owner)
    expect(result).to eq(:review)
  end

  it 'checks censor rules via streaming on oversize spreadsheets' do
    CensorRule.create!(text: 'SECRET_PROJECT', replacement: '[REDACTED]',
                       last_edit_editor: 'admin',
                       last_edit_comment: 'test rule')
    clean_bytes = OfficeFixtures.workbook(
      sheets: { 'xl/worksheets/sheet1.xml' =>
                  OfficeFixtures.sheet_xml([%w[Depot Spend], %w[North 100]]) }
    )
    matched_bytes = OfficeFixtures.workbook(
      sheets: { 'xl/worksheets/sheet1.xml' =>
                  OfficeFixtures.sheet_xml([%w[Depot Note],
                                            %w[North SECRET_PROJECT]]) }
    )
    stub_const('OfficePackage::MAX_TOTAL', 100)

    clean_doc = make_document(deliver_spreadsheet('big_clean.xlsx',
                                                  clean_bytes))
    expect(Disclosures::RequesterPublication.publish!(clean_doc, user: owner)).
      to eq(:published)

    matched_doc = make_document(deliver_spreadsheet('big_secret.xlsx',
                                                    matched_bytes))
    expect(Disclosures::RequesterPublication.publish!(matched_doc,
                                                      user: owner)).
      to eq(:review)
  end
end
