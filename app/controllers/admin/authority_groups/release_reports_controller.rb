module Admin::AuthorityGroups
  # Admin review queue for reports and complaints about published documents
  # (UGC) and external disclosure-log releases (search).
  class ReleaseReportsController < ::AdminController
    include FormDelivery

    PER_PAGE = 50
    FILTERS = %w[open resolved all].freeze

    before_action :find_report,
                  only: %i[show hide_release restore_release record_restoration
                           dismiss reply]

    def index
      @filter = FILTERS.include?(params[:status]) ? params[:status] : 'open'
      reasons = ::AuthorityGroups::ReleaseReport::REASONS
      @reason = reasons.include?(params[:reason]) ? params[:reason] : nil
      @open_count = ::AuthorityGroups::ReleaseReport.open.count
      @urgent_count = ::AuthorityGroups::ReleaseReport.open.urgent.count
      @resolved_count = ::AuthorityGroups::ReleaseReport.resolved.count
      @reports = filtered_reports.
                 includes(:resolved_by,
                          disclosure_document: { public_body: :translations },
                          external_release: { public_body: :translations }).
                 paginate(page: params[:page].to_i.clamp(1, 10_000),
                          per_page: PER_PAGE)
      @title = 'Content & release reports'
    end

    def show
      prepare_report
    end

    def hide_release
      return redirect_already_resolved unless @report.open?
      unless @report.disclosure_document || @report.matched_release
        return redirect_to admin_external_release_report_path(@report),
                           flash: { error: 'No linked document or release to ' \
                                           'remove. Dismiss with a note.' }
      end

      @report.resolve_hide!(by: current_user, note: params[:resolution_note])
      notice = if @report.document_report?
                 'Document withdrawn and report resolved.'
               else
                 'Release hidden and report resolved.'
               end
      redirect_to admin_external_release_reports_path, notice: notice
    end

    def restore_release
      return redirect_already_resolved unless @report.open?
      unless @report.matched_release
        return redirect_to admin_external_release_report_path(@report),
                           flash: { error: 'No matching release found to ' \
                                           'restore.' }
      end

      @report.resolve_restore!(by: current_user, note: params[:resolution_note])
      redirect_to admin_external_release_reports_path,
                  notice: 'Release restored and report resolved.'
    end

    def record_restoration
      return redirect_already_resolved unless @report.open?

      document = appealed_document
      note = params[:resolution_note]
      if document && @report.record_restoration!(document, by: current_user,
                                                           note: note)
        redirect_to admin_external_release_reports_path,
                    notice: 'Document restoration recorded.'
      else
        redirect_to admin_external_release_report_path(@report),
                    flash: { error: 'Check the document first. It must have ' \
                                    'been republished since this appeal.' }
      end
    end

    def dismiss
      return redirect_already_resolved unless @report.open?

      @report.resolve_dismiss!(by: current_user, note: params[:resolution_note])
      redirect_to admin_external_release_reports_path,
                  notice: 'Report dismissed.'
    end

    def reply
      if @report.reporter_email.blank?
        return redirect_to admin_external_release_report_path(@report),
                           flash: { error: 'This report has no email address.' }
      end
      @reply_body = params[:reply_body].to_s.strip
      @reply_subject = params[:reply_subject].to_s.squish.presence ||
                       "Re: Your report to #{site_name}"
      return reply_error('Enter a reply message.') if @reply_body.empty?
      unless MailHeaderValidator.plain?(@reply_subject)
        return reply_error('Check the subject of your reply.')
      end

      sent = deliver_form_mail(:report_reply, record_id: @report.id) do
        @report.send_reply!(subject: @reply_subject, body: @reply_body,
                            by: current_user)
      end
      unless sent
        # Do not display a rolled-back audit entry or retry an uncertain send.
        @report.reload
        return reply_error('We couldn’t confirm delivery. Check whether the ' \
                           'reply went out before sending it again.')
      end

      redirect_to admin_external_release_report_path(@report),
                  notice: 'Reply sent to reporter and recorded.'
    end

    private

    def reply_error(message)
      flash.now[:error] = message
      prepare_report
      render :show, status: :unprocessable_content
    end

    def prepare_report
      @document = @report.disclosure_document
      @release = @report.matched_release
      @appealed_document = appealed_document
      @other_reports = related_reports
      @title = "Report ##{@report.id}"
    end

    def find_report
      @report = ::AuthorityGroups::ReleaseReport.
                includes(:resolved_by,
                         disclosure_document: { public_body: :translations },
                         external_release: { public_body: :translations }).
                find(params[:id])
    end

    # Parse public document URLs locally without fetching or exposing matches.
    def appealed_document
      return unless @report.reason == 'removal_appeal'
      return if @report.document_report? || @report.matched_release

      public_id = local_document_id(@report.reported_url)
      return unless public_id

      document = Disclosures::Document.find_by(public_id: public_id)
      document if document&.ever_published?
    end

    def local_document_id(reported_url)
      url = reported_url.to_s.partition('?').first.delete_suffix('/').
        delete_suffix('/download')
      public_id = url.rpartition('/').last
      return unless Disclosures::Document::PUBLIC_ID.match?(public_id)

      %w[https http].each do |scheme|
        return public_id if url == disclosure_document_url(public_id,
                                                          protocol: scheme)
      end
      nil
    end

    def filtered_reports
      scope = case @filter
              when 'resolved'
                ::AuthorityGroups::ReleaseReport.resolved.newest_first
              when 'all'
                ::AuthorityGroups::ReleaseReport.newest_first
              else
                ::AuthorityGroups::ReleaseReport.open.prioritised
              end
      @reason ? scope.where(reason: @reason) : scope
    end

    def related_reports
      scope = ::AuthorityGroups::ReleaseReport.where.not(id: @report.id)
      conditions = []
      binds = {}
      document = @document || @appealed_document
      if document
        conditions << 'disclosure_document_id = :doc_id'
        binds[:doc_id] = document.id
      end
      if @release
        conditions << 'external_release_id = :rel_id'
        binds[:rel_id] = @release.id
      end
      if @report.reported_url.present?
        conditions << 'reported_url = :url'
        binds[:url] = @report.reported_url
      end
      return [] if conditions.empty?

      scope.where(conditions.join(' OR '), binds).newest_first.limit(20).to_a
    end

    def redirect_already_resolved
      redirect_to admin_external_release_report_path(@report),
                  flash: { error: 'This report has already been resolved.' }
    end
  end
end
