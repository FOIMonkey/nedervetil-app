# Administrative management of Disclosures::Document records.
class Admin::Disclosures::DocumentsController < Admin::Disclosures::BaseController
  include ::Disclosures::DocumentManagement
  include ::Disclosures::DocumentProgress

  skip_before_action :html_response, only: %i[download page_image work]
  before_action :find_document, except: :create
  before_action(except: :create) { require_ability(:admin) }
  read_only except: %i[manage edit download page_image work]

  def manage
    super
    prepare_draft_preview if @pages.empty? && @document.servable?
  end

  def download
    raise ActiveRecord::RecordNotFound unless @document.servable?

    send_attachment_file(@document)
  end

  def page_image
    page = @document.pages.find_by(number: page_number)
    return send_png(page.image) if page&.image&.attached?
    raise ActiveRecord::RecordNotFound unless @document.servable?

    attachment = @document.foi_attachment
    path = draft_previews(attachment, attachment.body.to_s).png(page_number)
    send_png_content(path: path.to_s)
  rescue ArgumentError, AttachmentManagement::Unsupported
    raise ActiveRecord::RecordNotFound
  end

  def publish
    require_ability(:publish_document)
    seen = ::Disclosures::Seen.check([@document], params[:seen])
    unless seen.current?
      return redirect_with(admin_disclosure_manage_document_path(@document),
                           error: ::Disclosures::Seen.admin_message(seen,
                                                                    @document))
    end

    work = ::Disclosures::DocumentWork.enqueue!(
      'admin_publish', [@document],
      user: current_user, seen: seen.sources,
      input: { seen_event: seen.event_id(@document) }
    )
    redirect_to work_path(work), status: :see_other
  rescue ::Disclosures::Error => e
    redirect_with(admin_disclosure_manage_document_path(@document),
                  error: e.message)
  end

  def work
    require_ability(:manage_document)
    work = ::Disclosures::DocumentWork.find_by!(
      id: params[:work_id], document: @document, user: current_user,
      kind: 'admin_publish'
    )
    show_document_work(work, work_path(work)) do
      path = admin_disclosure_manage_document_path(@document)
      if work.succeeded?
        redirect_with(path, notice: work.result['notice'])
      else
        redirect_with(path, error: document_work_error(work))
      end
    end
  end

  def erase
    require_ability(:erase_document)
    unless params[:confirm] == '1'
      return redirect_with(
        admin_disclosure_manage_document_path(@document),
        error: 'Tick that you want to erase every file of this document.'
      )
    end

    ::Disclosures::Publication.new(@document, user: current_user).erase!
    redirect_with(admin_disclosure_manage_document_path(@document),
                  notice: 'Erased. Only a record of the document is left.')
  end

  private

  def manage_path(document)
    admin_disclosure_manage_document_path(document)
  end

  def work_path(work)
    admin_disclosure_document_work_path(@document, work_id: work.id)
  end

  def prepare_draft_preview
    attachment = @document.foi_attachment
    # Reading an unmasked draft can change the stored file and its timestamp.
    mask_on_read = !attachment.masked? && !attachment.is_public?
    bytes = attachment.body.to_s
    attachment.reload if mask_on_read
    format = ::Disclosures::Formats.for(attachment.content_type,
                                        attachment.filename,
                                        bytes)
    if %w[text csv].include?(format) || @document.source_kind == 'email_text'
      @draft_text = convert_string_to_utf8(bytes.dup, 'UTF-8').string.
        gsub("\r\n", "\n")
    else
      @draft_page_count = draft_page_count(attachment, bytes, format)
    end
  end

  def draft_page_count(attachment, bytes, format)
    return 0 unless draft_previewable?(attachment, format)

    draft_previews(attachment, bytes).page_count
  rescue AttachmentManagement::Unsupported
    0
  end

  def draft_previewable?(attachment, format)
    format == 'pdf' ||
      AttachmentManagement.engine(job: nil).
        coder_for(attachment.content_type).present?
  end

  def draft_previews(attachment, bytes)
    AttachmentManagement::Previews.new(
      attachment_id: attachment.id,
      sha256: Digest::SHA256.hexdigest(bytes),
      content_type: attachment.content_type
    ) { bytes }
  end
end
