# Require plain text; reject RFC 2047 encoded words that could decode to
# newlines in mail headers.
class MailHeaderValidator < ActiveModel::EachValidator
  def validate_each(record, attribute, value)
    return if value.nil?
    return if self.class.plain?(value, maximum: options.fetch(:maximum, 998))

    record.errors.add(attribute, options.fetch(:message))
  end

  def self.plain?(value, maximum: 998)
    value.is_a?(String) && value.valid_encoding? && value.length <= maximum &&
      !value.match?(/[\x00-\x1f\x7f]|=\?[^?\s]+\?[bq]\?/i)
  end

  def self.address?(value)
    plain?(value, maximum: 254) && value.match?(/\A[^\s<>@]+@[^\s<>@]+\z/) &&
      MySociety::Validate.is_valid_email(value).present?
  end
end
