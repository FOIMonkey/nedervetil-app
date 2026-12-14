# == Schema Information
#
# Table name: raw_emails
#
#  id               :integer          not null, primary key
#  created_at       :datetime
#  updated_at       :datetime
#  erased_at        :datetime
#  message_id       :string
#  message_checksum :string
#  read_at          :datetime
#

# Copyright (c) 2008 UK Citizens Online Democracy. All rights reserved.
# Email: hello@mysociety.org; WWW: http://www.mysociety.org/

# Stores the unaltered RFC 822 email for an IncomingMessage in Active Storage,
# parsing headers on demand and supporting expiry and administrative erasure.
class RawEmail < ApplicationRecord
  class UnmaskedAttachmentsError < StandardError; end

  KEPT_FOR = 120.days

  include Erasable

  has_one :incoming_message,
          inverse_of: :raw_email

  has_one :info_request, through: :incoming_message

  has_many :foi_attachments, through: :incoming_message

  extend BackgroundFileAnalysis
  has_background_analyzed_file service: :raw_emails

  scope :expired, ->(at = Time.current) {
    joins(:file_attachment, incoming_message: :info_request).
      where.not(read_at: nil).
      where(erased_at: nil).
      where.not(info_requests: { url_title: 'holding_pen' }).
      where(
        'COALESCE(info_requests.last_activity_at, ' \
        'info_requests.created_at) <= ?',
        at - KEPT_FOR
      )
  }

  after_touch :invalidate_attention_prediction, if: :erased_at?
  after_update :invalidate_attention_prediction,
               if: -> { saved_change_to_erased_at? && erased_at? }

  delegate :date, to: :mail

  delegate :expire, :log_event, to: :info_request

  def self.purge_expired!(at = Time.current)
    expired(at).find_each do |raw_email|
      raw_email.file.purge_later
      raw_email.forget_finished_inbound!(include_failed: false)
    end
  end

  def read?
    read_at.present?
  end

  def kept?
    file.attached? && erased_at.nil?
  end

  def expired?
    read? && erased_at.nil? && !file.attached?
  end

  def mark_read!
    return if read?

    update_columns(read_at: Time.current)
    ActiveRecord.after_all_transactions_commit do
      RawEmail::ForgetInboundJob.perform_later(self)
    end
  end

  def inbound_email(lock: false)
    ActionMailbox::InboundEmail.lock(lock).find_by(
      message_id: message_id,
      message_checksum: message_checksum
    ) if self[:message_id] && self[:message_checksum]
  end

  def forget_finished_inbound!(include_failed: false)
    transaction do
      inbound = inbound_email(lock: true)
      next unless inbound
      next :routing if inbound.pending? || inbound.processing?

      if inbound.delivered? || inbound.bounced? ||
         (include_failed && inbound.failed?)
        inbound.destroy!
      end
    end
  end

  def addresses(include_invalid: false)
    MailHandler.get_all_addresses(mail, include_invalid: include_invalid)
  end

  def valid_to_reply_to?
    ReplyToAddressValidator.valid?(from_email) &&
      !empty_return_path? &&
      !auto_submitted?
  end

  def empty_from_field?
    mail.from_addrs.nil? || mail.from_addrs.empty?
  end

  def mail=(new_mail)
    @data = new_mail.raw_source # If mail library is passed a string
    @data = new_mail.encoded if @data.empty? # or if built using the DSL
    @mail = nil

    file.attach(
      io: StringIO.new(@data),
      filename: "#{incoming_message_id}.eml",
      content_type: 'message/rfc822'
    )
  end

  def mail
    @mail ||= mail!
  end

  def mail!
    @mail = Mail.from_source(data)
  end

  def data=(new_data)
    new_mail = new_data if new_data.is_a?(Mail::Message)
    new_mail ||= (
      new_data.force_encoding(Encoding::BINARY)
      Mail.new(new_data)
    )

    self.mail = new_mail
  end

  def data
    @data ||= file.download if file.attached?
  end

  def data_as_text
    data&.encode('UTF-8', invalid: :replace,
                          undef: :replace,
                          replace: '')
  end

  def from_name
    MailHandler.get_from_name(mail)
  end

  def from_email
    MailHandler.get_from_address(mail)
  end

  def from_email_domain
    PublicBody.extract_domain_from_email(from_email)
  end

  def subject
    MailHandler.get_subject(mail)
  end

  def storage_key
    file.blob.key if file&.attached?
  end

  def message_id
    return self[:message_id] if self[:message_id].present?
    return unless data

    # taken from https://github.com/rails/rails/blob/624fe3c/actionmailbox/app/models/action_mailbox/inbound_email/message_id.rb#L27-L35
    message_id = begin
                   mail.message_id
                 rescue
                   nil
                 end
    message_id ||= Mail::MessageIdField.new(
      "<#{message_checksum}@#{::Socket.gethostname}.mail>"
    ).message_id

    update_column(:message_id, message_id)
    message_id
  end

  def message_checksum
    return self[:message_checksum] if self[:message_checksum].present?
    return unless data

    # taken from https://github.com/rails/rails/blob/624fe3c/actionmailbox/app/models/action_mailbox/inbound_email/message_id.rb#L17
    message_checksum = OpenSSL::Digest::SHA1.hexdigest(data)

    update_column(:message_checksum, message_checksum)
    message_checksum
  end

  private

  def empty_return_path?
    MailHandler.empty_return_path?(mail)
  end

  def auto_submitted?
    MailHandler.get_auto_submitted(mail)
  end

  def request_id
    info_request.id.to_s
  end

  def incoming_message_id
    incoming_message.id.to_s
  end

  def invalidate_attention_prediction
    IncomingAttention::Prediction.invalidate_message(
      incoming_message&.id, 'raw_erased'
    )
  end
end
