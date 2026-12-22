module AuthorityGroups
  # No-login reporting and complaints form for published documents (UGC) and
  # external disclosure-log releases (search), with honeypot, Turnstile, and
  # rate limiting.
  class ReleaseReportsController < ::ApplicationController
    include TurnstileCheck
    include FormDelivery

    before_action :keep_no_turbo_copy!
    before_action :catch_spam, only: :create
    before_action :set_turnstile_required
    before_action :set_no_crawl_headers
    read_only only: :create
    rate_limit to: 20, within: 10.minutes, only: :new,
               name: 'external-release-report-view'
    rate_limit to: 10, within: 1.hour, only: :create,
               name: 'external-release-report'

    def new
      @document = find_listed_document(params[:document_id])
      @release = @document ? nil : find_visible_release(params[:release_id])
      @return_to = safe_return_to(params[:return_to])
      allowed = ReleaseReport.reasons_for(document: @document,
                                          release: @release)
      raw_reason = params[:reason].to_s
      reason = raw_reason if allowed.include?(raw_reason)
      @report = ReleaseReport.new(
        disclosure_document: @document,
        external_release: @release,
        reason: reason,
        reporter_email: @user&.email
      )
      set_title
    end

    def create
      @document = find_listed_document(report_params[:document_id])
      @release = if @document
                   nil
                 else
                   find_visible_release(report_params[:external_release_id])
                 end
      @return_to = safe_return_to(params[:return_to])
      @report = build_report
      if @turnstile_required
        refusal = turnstile_refusal('external_release_report')
      end
      if refusal
        @report.errors.add(:base, refusal)
        set_title
        render :new, status: :unprocessable_content
      elsif save_report
        deliver_form_mail(:report, record_id: @report.id) do
          @report.notify_admins
        end
        redirect_to after_report_path, notice: thanks_notice(@report)
      else
        set_title
        render :new, status: :unprocessable_content
      end
    end

    private

    def find_listed_document(public_id)
      return nil if public_id.blank?
      return nil unless public_id.to_s.match?(Disclosures::Document::PUBLIC_ID)

      Disclosures::Document.listed.includes(public_body: :translations).
        find_by(public_id: public_id)
    end

    def find_visible_release(id)
      return nil if id.blank?

      ExternalRelease.visible.includes(public_body: :translations).
        find_by(id: id)
    end

    def report_params
      @report_params ||= params.expect(
        external_release_report: %i[external_release_id document_id reason
                                    details reporter_email reported_url]
      )
    end

    def build_report
      attrs = report_params.except(:external_release_id, :document_id).
        merge(disclosure_document: @document, external_release: @release)
      attrs[:reported_url] = disclosure_document_url(@document) if @document
      allowed = ReleaseReport.reasons_for(document: @document,
                                          release: @release)
      attrs[:reason] = nil unless allowed.include?(attrs[:reason])
      ReleaseReport.new(attrs)
    end

    def save_report
      subject = removed_subject
      return @report.save unless subject && @report.valid?

      @report.assign_attributes(subject)
      return true if @report.save

      @report.assign_attributes(reported_url: nil, reported_title: nil)
      false
    end

    def removed_subject
      return nil if @document || @release

      public_id = report_params[:document_id].to_s
      if public_id.match?(Disclosures::Document::PUBLIC_ID)
        document = Disclosures::Document.find_by(public_id: public_id)
        return nil unless document&.ever_published?

        return { reported_url: disclosure_document_url(document),
                 reported_title: document.title }
      end

      release = ExternalRelease.find_by(id: report_params[:external_release_id])
      release && { reported_url: release.url, reported_title: release.title }
    end

    def safe_return_to(value)
      path = value.to_s.strip
      return nil if path.empty? || path.length > 500
      return nil unless path.start_with?('/') && !path.start_with?('//')
      return nil if path.match?(/[\\[:cntrl:][:space:]]/)
      return nil if path.start_with?('/report')

      path
    end

    def after_report_path
      return @return_to if @return_to

      @document ? disclosure_document_path(@document) : external_releases_path
    end

    def catch_spam
      fields = params[:external_release_report]
      return unless fields.is_a?(ActionController::Parameters)
      return if fields[:website].blank?

      redirect_to external_releases_path
    end

    def set_turnstile_required
      @turnstile_required = !@user
    end

    def set_title
      @title = if @document
                 _('Report a published document')
               elsif @release
                 _('Report a disclosure log link')
               elsif @report.reason == 'removal_appeal'
                 _('Appeal a removal')
               else
                 _('Report content or a search issue')
               end
    end

    def thanks_notice(report)
      if report.reason == 'removal_appeal'
        _('We’ve received your appeal. An administrator will review it.')
      else
        _('Thank you. Your report has been recorded and will be reviewed.')
      end
    end
  end
end
