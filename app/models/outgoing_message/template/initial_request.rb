class OutgoingMessage
  module Template
    # Default letter template for an initial request or general authority
    # follow-up, falling back to a placeholder salutation before an authority
    # is chosen.
    class InitialRequest
      def body(opts = {})
        assert_required_keys(opts, :public_body_name)
        template_string(opts)
      end

      def self.placeholder_salutation
        PlainTextTranslation._('Dear {{placeholder_body_name}},',
                               placeholder_body_name: placeholder_body_name)
      end

      # Separate so that it can be referred to directly elsewhere (e.g. to
      # pass to javascript functions that have to replicate placeholders)
      def self.placeholder_body_name
        PlainTextTranslation._('[Authority name]')
      end

      def salutation(replacements = {})
        if replacements[:public_body_name]
          PlainTextTranslation._("Dear {{public_body_name}},", replacements)
        else
          self.class.placeholder_salutation
        end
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

      def assert_required_keys(hash, *required_keys)
        required_keys.each do |required_key|
          unless hash.key?(required_key)
            raise ArgumentError, "Missing required key: #{required_key}"
          end
        end
      end
    end
  end
end
