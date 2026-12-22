require 'net/smtp'

# Delivers form notification emails without automatic retry or logging form
# content or provider errors. Contact requires email delivery; reports and
# authority suggestions are already persisted before notification.
module FormDelivery
  private

  def deliver_form_mail(form, record_id: nil)
    yield
    true
  rescue IOError, SystemCallError, SocketError, Timeout::Error,
         Net::SMTPError, Net::ProtocolError, OpenSSL::SSL::SSLError => e
    reference = " id=#{record_id}" if record_id
    Rails.logger.error(
      "form_delivery_failed form=#{form}#{reference} error=#{e.class}"
    )
    false
  end
end
