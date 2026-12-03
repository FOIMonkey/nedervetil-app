require 'spec_helper'

RSpec.describe Disclosures::Renderer::PDF do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include_context 'with document OCR off'

  let(:owner) { FactoryBot.create(:user, name: 'Rowan Requester') }
  let(:info_request) { FactoryBot.create(:info_request, user: owner) }
  let(:runs) { [] }

  def letter(pages, info: {}, **options)
    AttachmentFixtures.pdf(
      pages: Array.new(pages) do |index|
        AttachmentFixtures.letter_page(
          secret: "Depot rota, sheet #{index + 1}", **options
        )
      end,
      info: info
    )
  end

  # Renders again with every tool run recorded; the block may fail a run.
  def rendered(pdf)
    document = delivered_document(info_request, 'rota.pdf', 'application/pdf',
                                  pdf, by: owner)
    allow(AttachmentManagement::Command).
      to receive(:run).
      and_wrap_original do |original, program, *args, **options|
        run = [program, *args.map(&:to_s)]
        runs << run
        yield run if block_given?
        original.call(program, *args, **options)
      end
    render_document(document)
    document.reload
  end

  def ran(program, *first)
    runs.count { |run| run.first(first.size + 1) == [program, *first] }
  end

  it 'asks for the page count and sizes once, however many pages' do
    document = rendered(letter(3))

    expect(document.page_count).to eq(3)
    # The file's properties and page count, then the sizes of every page.
    expect(ran('pdfinfo')).to eq(2)
    # A greyscale render for the hidden-text check and a PNG to show.
    expect(ran('pdftoppm')).to eq(6)
    expect(ran('magick', 'identify')).to eq(0)
    expect(ran('pdffonts') + ran('pdfimages')).to eq(0)
  end

  it 'records each page image’s own width and height' do
    document = rendered(
      AttachmentFixtures.pdf(
        pages: [AttachmentFixtures.letter_page(secret: 'Upright'),
                AttachmentFixtures.letter_page(secret: 'Wide',
                                               size: [842, 595])]
      )
    )

    sizes = document.pages.map do |page|
      AttachmentFixtures.
        magick('identify', '-format', '%w %h', 'png:-',
               stdin: page.image.download).split.map(&:to_i)
    end
    expect(document.pages.map { |page| [page.width, page.height] }).
      to eq(sizes)
    expect(sizes.first.first).to be < sizes.first.last
    expect(sizes.last.first).to be > sizes.last.last
  end

  it 'refuses a later page whose image is wider than the most allowed' do
    # 510 inches wide: 5,100 pixels at the lowest resolution a page is drawn at.
    long = { texts: [{ x: 72, y: 30, text: 'Long', size: 12 }],
             size: [36_720, 72] }
    pdf = AttachmentFixtures.pdf(
      pages: [AttachmentFixtures.letter_page(secret: 'Upright'), long]
    )

    expect { rendered(pdf) }.to raise_error(
      AttachmentManagement::Command::Failed, 'the page image is too large'
    )
  end

  it 'lists the properties, annotations and attached files it finds' do
    document = rendered(
      letter(2, info: { Author: 'Rowan Requester' }, note: 'Ask Rowan')
    )

    expect(document.hidden_content).to include(
      'PDF properties: Author “Rowan Requester”',
      '2 annotations (comments, notes or links)'
    )
    expect(ran('pdfdetach')).to eq(1)
  end

  it 'asks page by page when the sizes can’t be read in one go' do
    document = rendered(letter(3)) do |run|
      if run.first(5) == %w[pdfinfo -f 1 -l 3]
        raise AttachmentManagement::Command::Failed, 'pdfinfo: synthetic'
      end
    end

    expect(document.page_count).to eq(3)
    expect(document.pages.map(&:text)).to all(include('Depot rota, sheet'))
    # One failed, then one for each greyscale render and each PNG.
    expect(ran('pdfinfo', '-f')).to eq(7)
  end
end
