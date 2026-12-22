module Disclosures
  class Renderer
    # Base renderer producing page rows and uploaded image references.
    class Kind
      # A PNG's signature and the start of its first chunk, which holds the
      # width and height.
      PNG_START = "\x89PNG\r\n\x1A\n\x00\x00\x00\rIHDR".b.freeze

      def initialize(document, attachment, format, outcome)
        @document = document
        @attachment = attachment
        @format = format
        @outcome = outcome
      end

      # office_read: OfficePackage::Isolated read for #office_sections.
      def render(job, office_read = nil)
        @job = job
        @office_read = office_read
        pages(job.input, job.scratch)
      end

      # OfficePackage::Isolated sections this renderer needs in one pass.
      def office_sections
        []
      end

      private

      attr_reader :document, :attachment, :format, :job, :outcome,
                  :office_read

      def findings_sections(ooxml)
        return [] unless ooxml
        unless RuleCheck::FORMATS.include?(format) &&
               RuleCheck.rules_for(document).any?
          return ['hidden']
        end

        %w[hidden strings]
      end

      def office_findings(path, read = office_read,
                          ooxml: Formats.ooxml?("file#{safe_extension}"))
        if ooxml
          spreadsheet = format == 'spreadsheet'
          HiddenRisk.findings(path, document, read: read,
                                              spreadsheet: spreadsheet).
            each { |finding| scored(finding) }
        else
          outcome.findings << Inspector::UNLISTED
        end
        rule_check(path, read)
      end

      def rule_check(path, read = nil)
        return unless RuleCheck::FORMATS.include?(format)

        rules = RuleCheck.rules_for(document)
        outcome.notes['rules_read'] = rules.map(&:id).sort
        return unless RuleCheck.found?(document, File.binread(path),
                                       format: format, rules: rules,
                                       read: read)

        outcome.notes['rule_matches'] = true
      end

      def scored(finding)
        outcome.findings << finding.label
        outcome.risky << finding.label if finding.high?
      end

      def add_image_page(number, label, png, text, source)
        bytes = AttachmentManagement.read_output(png, job: job, max: MAX_PNG)
        width, height = png_size(bytes)
        blob = outcome.staging.upload(bytes, filename: "page-#{number}.png",
                                             content_type: 'image/png')
        attributes = { number: number, label: label, kind: 'image',
                       width: width, height: height, text_source: source,
                       text: masked(number, text) }
        outcome.pages << Prepared::Page.new(attributes, blob, nil)
      end

      def add_text_page(number, label, kind, text, source, checked: text,
                        **attributes)
        attributes = attributes.merge(number: number, label: label, kind: kind,
                                      text: masked(number, text, checked),
                                      text_source: source)
        outcome.pages << Prepared::Page.new(attributes, nil, nil)
      end

      def masked(number, text, checked = text)
        raw = Masking.clean(text)
        seen = checked.equal?(text) ? raw : Masking.clean(checked)
        outcome.always_removed << number if Masking.always_removed?(seen)
        check_text_rules(seen)
        clean = raw.first(MAX_PAGE_TEXT).gsub(
          XED_EMAIL,
          AlaveteliTextMasker::DEFAULT_TEXT_MASKS.
            dig(:email_address, :replacement)
        )
        result = Masking.apply(clean, document)
        outcome.masked << number if result != clean
        masked_on_page(number)
        result
      end

      def masked_on_page(number)
        shown = outcome.flagged_text[number] or return

        shown = Masking.clean(shown).first(MAX_PAGE_TEXT)
        outcome.always_removed << number if Masking.always_removed?(shown)
        check_text_rules(shown)
        return if Masking.apply(shown, document) == shown

        outcome.masked << number
      end

      def check_text_rules(text)
        return if outcome.notes['rule_matches']

        rules = (@rules_for_document ||= RuleCheck.rules_for(document))
        return if rules.empty?

        outcome.notes['rule_matches'] = true if RuleCheck.matched?(rules, text)
      rescue RuleCheck::Unreadable
        outcome.notes['rule_matches'] = true
      end

      def thumbnail(png, dir)
        thumb = File.join(dir, 'thumbnail.png')
        AttachmentManagement::Command.run(
          'magick', *MAGICK_LIMITS, "png:#{png}", '-thumbnail', THUMBNAIL,
          '-strip', "png:#{thumb}", job: job, timeout: 60
        )
        bytes = AttachmentManagement.read_output(thumb, job: job, max: MAX_PNG)
        outcome.thumbnail = outcome.staging.upload(
          bytes, filename: 'thumbnail.png', content_type: 'image/png'
        )
      end

      def ocr(number)
        return nil unless Disclosures.ocr?

        if outcome.ocr_used >= Disclosures.ocr_max_pages
          outcome.ocr_skipped << number
          return nil
        end
        outcome.ocr_used += 1
        text = yield
        text.to_s.strip.length >= 10 ? text : nil
      end

      def safe_extension
        @safe_extension ||= Formats.safe_extension(attachment.filename,
                                                   attachment.content_type)
      end

      def png_size(bytes)
        unless bytes.byteslice(0, PNG_START.bytesize).b == PNG_START &&
               bytes.bytesize >= PNG_START.bytesize + 8
          raise AttachmentManagement::Command::Failed,
                'the page image is not a PNG'
        end

        size = bytes.byteslice(PNG_START.bytesize, 8).unpack('NN')
        if size.max > AttachmentManagement::Engines::Raster::MAX_SIDE
          raise AttachmentManagement::Command::Failed,
                'the page image is too large'
        end

        size
      end
    end
  end
end
