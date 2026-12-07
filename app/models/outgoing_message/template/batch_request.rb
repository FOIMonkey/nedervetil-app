class OutgoingMessage
  module Template
    # Default letter template for batch requests, using a placeholder
    # salutation that OutgoingMessage.fill_in_salutation fills per authority.
    class BatchRequest
      def self.placeholder_salutation
        PlainTextTranslation._('Dear [Authority name],')
      end

      def body(opts = {})
        template_string(opts)
      end

      def salutation(_replacements = {})
        self.class.placeholder_salutation
      end

      def letter(replacements = {})
        if replacements[:letter]
          "\n\n#{ replacements[:letter] }"
        else
          ''
        end
      end

      def signoff(replacements = {})
        PlainTextTranslation._("Yours faithfully,", replacements)
      end

      private

      def template_string(replacements)
        msg = salutation(replacements)
        msg += letter(replacements)
        msg += "\n\n\n\n"
        msg += signoff(replacements)
        msg + "\n\n"
      end
    end
  end
end
