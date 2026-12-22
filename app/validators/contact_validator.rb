# Copyright (c) 2008 UK Citizens Online Democracy. All rights reserved.
# Email: hello@mysociety.org; WWW: http://www.mysociety.org/

# ActiveModel form object validating contact-form submissions (name, email
# format, subject and message) for HelpController#contact.
class ContactValidator
  include ActiveModel::Validations

  attr_accessor :name, :email, :subject, :message, :comment

  validates_presence_of :name, message: N_("Please enter your name")
  validates_presence_of :email, message: N_("Please enter your email address")
  validates_presence_of :subject, message: N_("Please enter a subject")
  validates_presence_of :message,
                        message: N_("Please enter the message you want to send")
  validates :name, mail_header: {
    maximum: 255,
    message: N_('Enter your name on one line, up to 255 characters')
  }
  validates :subject, mail_header: {
    message: N_('Enter a subject on one line, up to 998 characters')
  }
  validate :email_format, if: -> { email.present? }

  def initialize(attributes = {})
    attributes.each do |name, value|
      send("#{name}=", value)
    end
  end

  private

  def email_format
    return if MailHeaderValidator.address?(email)

    errors.add(:email, _("Email doesn't look like a valid address"))
  end
end
