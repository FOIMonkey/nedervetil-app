# Sends admin alert emails when a visitor reports a published document or
# external disclosure-log release (prioritising illegal/harmful reports).
class ReleaseReportMailer < ApplicationMailer
  def new_report(report)
    @report = report
    @document = report.disclosure_document
    @release = report.matched_release

    if @report.reporter_email.present?
      set_reply_to_headers('Reply-To' => @report.reporter_email)
    end

    mail(from: MailHandler.address_from_name_and_email(site_name,
                                                       blackhole_email),
         to: contact_from_name_and_email,
         subject: report_subject(@report))
  end

  private

  def report_subject(report)
    prefix = report.priority? ? '[URGENT] Content report' : 'Content report'
    title = report.display_title.to_s.squish.truncate(80)
    "#{prefix} (#{report.reason_label}): #{title}"
  end
end
