module RequestLetter
  # Count the editable text, before display formatting folds blank lines.
  # Match textarea newlines and the whitespace trimmed from saved drafts.
  module Length
    REQUEST = 3_000
    FOLLOWUP = 10_000

    module_function

    def count(text)
      Whitespace.trim(text.to_s.gsub(/\r\n?/, "\n")).length
    end

    def over_request?(text)
      count(text) > REQUEST
    end

    def validate(record, text, limit)
      message = error(text, limit)
      record.errors.add(:body, :letter_too_long, message: message) if message
    end

    def error(text, limit)
      excess = count(text) - limit
      return unless excess.positive?

      n_('Your message is {{count}} character over the limit of {{limit}}. ' \
         'Shorten it before sending.',
         'Your message is {{count}} characters over the limit of {{limit}}. ' \
         'Shorten it before sending.', excess,
         count: excess.to_fs(:delimited), limit: limit.to_fs(:delimited))
    end
  end
end
