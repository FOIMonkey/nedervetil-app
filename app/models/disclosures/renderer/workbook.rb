module Disclosures
  class Renderer
    # A spreadsheet: each sheet as a page of text.
    class Workbook < Kind
      def office_sections
        return [] if legacy_xls?

        [*findings_sections(Formats.ooxml?("file#{safe_extension}")), 'sheets']
      end

      private

      # A legacy workbook is read once LibreOffice has converted it, from the
      # file it leaves in the scratch area.
      def pages(path, _dir)
        return render_workbook(path, office_read) unless legacy_xls?

        source = LegacyOffice.to_ooxml(nil, target: 'xlsx', extension: '.xls',
                                            job: job, input_path: path)
        sections = [*findings_sections(Formats.ooxml?(source)), 'sheets']
        OfficePackage::Isolated.read(sections, path: source,
                                               sheets: Sheets.limits) do |read|
          render_workbook(source, read)
        end
      rescue LegacyOffice::ConversionError,
             AttachmentManagement::ZipGuard::Refused => e
        record_unreadable_preview(e)
      end

      def render_workbook(source, read)
        office_findings(source, read, ooxml: Formats.ooxml?(source))
        if outcome.findings.include?(_(HiddenRisk::UNREADABLE))
          outcome.notes['no_preview'] = 'unreadable'
          return
        end

        sheets = preview_sheets(read)
        if sheets.any?
          render_sheets(sheets)
        elsif %w[conditional_formatting too_large].
              include?(outcome.notes['no_preview'])
          check_unpreviewed_text(read)
        end
      end

      def check_unpreviewed_text(read)
        read.value('content_texts').each_slice(500) do |chunk|
          seen = Masking.clean(chunk.join("\n"))
          outcome.always_removed << 1 if Masking.always_removed?(seen)
          check_text_rules(seen)
          clean = seen.gsub(
            XED_EMAIL,
            AlaveteliTextMasker::DEFAULT_TEXT_MASKS.
              dig(:email_address, :replacement)
          )
          outcome.masked << 1 if Masking.apply(clean, document) != clean
        end
      rescue OfficePackage::Error, Zip::Error, Nokogiri::XML::SyntaxError => e
        record_unreadable_preview(e)
      end

      def preview_sheets(read)
        read.value('sheets').map { |sheet| Sheets::Sheet.new(**sheet) }
      rescue OfficePackage::Sheets::Refused => e
        record_sheets_refusal(e)
        []
      rescue OfficePackage::Error, Zip::Error, Nokogiri::XML::SyntaxError => e
        if OfficePackage::Hidden.size_refusal?(e) &&
           !outcome.findings.include?(_(HiddenRisk::UNREADABLE))
          record_oversize_preview
        else
          record_unreadable_preview(e)
        end
        []
      end

      def record_sheets_refusal(error)
        if error.reason == 'conditional_formatting'
          outcome.notes['no_preview'] = 'conditional_formatting'
          outcome.findings << _('This spreadsheet uses conditional ' \
                                'formatting, so no table preview is shown ' \
                                'here.')
        else
          record_oversize_preview
        end
      end

      def record_oversize_preview
        outcome.notes['no_preview'] = 'too_large'
        outcome.findings << _('This spreadsheet is too large to show as a ' \
                              'table here; it is available to download.')
      end

      def record_unreadable_preview(error)
        Rails.logger.warn('Disclosures::Renderer::Workbook unreadable: ' \
                          "#{error.class}: #{error.message}")
        outcome.notes['no_preview'] = 'unreadable'
        return unless outcome.risky.empty?

        scored(HiddenRisk::Finding.new(
                 _('This spreadsheet couldn’t be read to preview or check.'),
                 :high
               ))
      end

      def legacy_xls?
        Formats.legacy_xls?(attachment.content_type, attachment.filename)
      end

      def render_sheets(sheets)
        sheets.each_with_index do |sheet, index|
          text = sheet.text
          truncated = sheet.truncated? || text.length > MAX_PAGE_TEXT
          cell_findings(sheet)
          add_text_page(index + 1,
                        sheet.name.presence || "Sheet #{index + 1}",
                        'sheet',
                        text.first(MAX_PAGE_TEXT),
                        text_source,
                        checked: text,
                        rows: sheet.total_rows,
                        columns: sheet.total_columns,
                        truncated: truncated)
        end
        outcome.page_count = sheets.size
      end

      # Where a page's text is said to come from (Page#text_source).
      def text_source
        'sheet'
      end

      def cell_findings(sheet)
        if sheet.hidden_cells.to_i.positive?
          label = "Sheet “#{sheet.name}”: #{sheet.hidden_cells} " \
                  "#{'cell'.pluralize(sheet.hidden_cells)} whose " \
                  'values don’t show (hidden by their number format, ' \
                  'or text the colour of the cell)'
          high = HiddenRisk.high?(sheet.hidden_values, document,
                                  spreadsheet: true)
          scored(HiddenRisk::Finding.new(label, high ? :high : :low))
        end
        return unless sheet.unformatted_cells.to_i.positive?

        outcome.findings <<
          "Sheet “#{sheet.name}”: #{sheet.unformatted_cells} " \
          "#{'cell'.pluralize(sheet.unformatted_cells)} " \
          'in a number format this site can’t follow, shown here ' \
          'as stored'
      end
    end
  end
end
