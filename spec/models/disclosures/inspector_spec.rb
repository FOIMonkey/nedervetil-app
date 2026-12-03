require 'spec_helper'

RSpec.describe Disclosures::Inspector do
  unchecked = 'Annotations (comments, notes or links) couldn’t be checked ' \
              'in this PDF.'

  def findings(pdf)
    AttachmentManagement.sandboxed(input: pdf, input_name: 'file.pdf') do |job|
      described_class.pdf(job.input, job.scratch, job: job)
    end
  end

  def qpdf(pdf, *options)
    Dir.mktmpdir do |dir|
      File.binwrite("#{dir}/in.pdf", pdf)
      system('qpdf', *options, "#{dir}/in.pdf", "#{dir}/out.pdf",
             exception: true)
      File.binread("#{dir}/out.pdf")
    end
  end

  # One note listed in its page, and three in a list that is an object of
  # its own.
  def separate_list
    page = '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] '
    note = '<< /Type /Annot /Subtype /Text /Rect [20 20 40 40] ' \
           '/Contents (A note) >>'
    AttachmentFixtures.write(
      ['<< /Type /Catalog /Pages 2 0 R >>',
       '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
       "#{page}/Annots [6 0 R] >>",
       "#{page}/Annots 5 0 R >>",
       '[7 0 R 8 0 R 9 0 R]',
       note, note, note, note],
      root: 1, info: nil
    )
  end

  let(:noted) do
    AttachmentFixtures.pdf(
      pages: [AttachmentFixtures.letter_page(secret: 'One', note: 'First'),
              AttachmentFixtures.letter_page(secret: 'Two', note: 'Second'),
              AttachmentFixtures.letter_page(secret: 'Three')]
    )
  end

  it 'finds nothing in a PDF with no annotations' do
    pdf = AttachmentFixtures.pdf(
      pages: [AttachmentFixtures.letter_page(secret: 'One')]
    )
    expect(findings(pdf)).to eq([])
  end

  it 'counts the annotations listed in each page' do
    expect(findings(noted)).
      to eq(['2 annotations (comments, notes or links)'])
  end

  it 'counts annotations in a list kept as an object of its own' do
    expect(findings(separate_list)).
      to eq(['4 annotations (comments, notes or links)'])
  end

  it 'counts annotations kept in compressed object streams' do
    packed = qpdf(noted, '--object-streams=generate')
    expect(packed).to include('/ObjStm')
    expect(packed).not_to include('/Annots')
    expect(findings(packed)).
      to eq(['2 annotations (comments, notes or links)'])
  end

  it 'counts annotations in a PDF that opens without its password' do
    locked = qpdf(noted, '--encrypt', '--user-password=',
                  '--owner-password=synthetic-owner', '--bits=256', '--')
    expect(findings(locked)).
      to eq(['2 annotations (comments, notes or links)'])
  end

  it 'says so when a PDF needs a password to open' do
    expect(findings(AttachmentFixtures.encrypted_pdf(noted))).to eq([unchecked])
  end

  it 'says so when the file is not a PDF' do
    expect(findings("not a PDF\n" * 50)).to eq([unchecked])
  end
end
