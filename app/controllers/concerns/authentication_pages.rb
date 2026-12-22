# Authentication links, enrolment secrets and one-time recovery codes must not
# survive in Turbo's page snapshots or leave the page through a Referer.
module AuthenticationPages
  extend ActiveSupport::Concern

  included do
    before_action do
      keep_no_turbo_copy!
      set_no_crawl_headers
      SecureHeaders.use_secure_headers_override(request, :authentication)
    end
  end

  private

  def form_email(form)
    fields = params[form]
    return '' unless fields.is_a?(ActionController::Parameters)

    value = fields[:email]
    return '' unless value.is_a?(String) && !value.include?("\0")

    address = value.strip.downcase
    MailHeaderValidator.address?(address) ? address : ''
  end
end
