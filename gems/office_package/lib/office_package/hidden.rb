# frozen_string_literal: true

require 'office_package/excel_metadata'

module OfficePackage
  ##
  # What an Office file holds that its pages don't show, each item with the
  # text it carries, so the score tier can weigh it. The types Tidy removes
  # aren't looked for: a site can have Tidy remove them as a file is
  # published (Disclosures::Tidy).
  #
  # An item is readable when all of its text could be read: a data model, a
  # file embedded in a format this can't open, or more text than MAX_TEXTS,
  # isn't.
  #
  #   OfficePackage::Hidden.call(bytes)
  #   # => [#<Item type="hidden_sheet", name="Staff", texts=[...], ...>]
  class Hidden
    Item = Data.define(:type, :count, :name, :texts, :readable)

    MAX_TEXTS = 100_000
    MAX_CONTENT_TEXT_BYTES = 4 * 1024 * 1024
    MAX_SHARED_STRINGS_BYTES = 20 * 1024 * 1024
    SHEETS = %w[worksheet xlMacrosheet xlIntlMacrosheet].freeze
    STORIES = %w[header footer footnotes endnotes].freeze

    SIZE_REFUSALS = ['too large unpacked', 'a part over the size limit'].freeze
    MAX_SPREADSHEET_DOM_BYTES = 10 * 1024 * 1024

    def self.size_refusal?(error)
      error.is_a?(Refused) && SIZE_REFUSALS.include?(error.message)
    end

    def self.call(bytes)
      package = OfficePackage.read(bytes)
      return streaming_from_package(package) if stream_spreadsheet?(package)

      new(package).call
    rescue Refused => e
      raise unless size_refusal?(e)

      streaming_spreadsheet(bytes, e)
    end

    def self.stream_spreadsheet?(package)
      package.kind == :spreadsheet &&
        package.archive.entries.sum(&:uncompressed_size) >
          MAX_SPREADSHEET_DOM_BYTES
    end

    def self.streaming_spreadsheet(bytes, original_error)
      package = OfficePackage.read(bytes, limits: ExcelMetadata.limits)
      raise original_error unless package.kind == :spreadsheet

      streaming_from_package(package)
    end

    def self.streaming_from_package(package)
      counts = ExcelMetadata.from_package(package)
      embedded = ExcelMetadata.embedded_in_package(package)
      streaming_items(counts, embedded, package)
    end

    def self.streaming_items(counts, embedded, package)
      items = []
      [
        [:hidden_sheets, 'hidden_sheet'],
        [:hidden_rows, 'hidden_rows'],
        [:hidden_columns, 'hidden_columns'],
        [:pivot_cache, 'pivot_caches'],
        [:data_model, 'data_model']
      ].each do |key, type|
        count = counts[key].to_i
        next unless count.positive?

        items << Item.new(type: type, count: count, name: nil, texts: [],
                          readable: false)
      end
      [[:named_ranges, 'named_ranges'],
       [:external_links, 'external_links']].each do |key, type|
        count = counts[key].to_i
        next unless count.positive?

        items << Item.new(type: type, count: count, name: nil, texts: [],
                          readable: true)
      end
      if package.names.any? { |n| File.basename(n).casecmp?('vbaProject.bin') }
        items << Item.new(type: 'macros', count: 1, name: nil, texts: [],
                          readable: false)
      end
      emb_count = [
        embedded[:spreadsheets].size + embedded[:errors].size,
        package.names.count { |name| name.match?(%r{/embeddings/}i) }
      ].max
      if emb_count.positive?
        items << Item.new(type: 'embedded_files', count: emb_count, name: nil,
                          texts: [], readable: false)
      end
      items
    end

    def self.content_texts(bytes)
      package = OfficePackage.read(bytes, limits: ExcelMetadata.limits)
      unless package.kind == :spreadsheet
        total = package.archive.entries.sum(&:uncompressed_size)
        raise Refused, 'too large unpacked' if total > MAX_TOTAL
      end
      new(package).content_texts
    end

    attr_reader :package

    def initialize(package)
      @package = package
      @items = []
    end

    def call
      case package.kind
      when :spreadsheet then spreadsheet
      when :document then document
      when :presentation then presentation
      end
      embedded
      macros
      title
      @items
    end

    # Text of the parts a reader of each kind of file sees, for a file
    # embedded in another.
    def content_texts
      case package.kind
      when :spreadsheet then spreadsheet_content_texts
      when :document
        word_parts.flat_map { |part| node_texts(package.xml(part), 't') }
      when :presentation
        package.names.select { |name| name.match?(%r{\Appt/slides/}i) }.
          select { |name| package.xml_part?(name) }.
          flat_map { |part| node_texts(package.xml(part), 't') }
      else []
      end
    end

    private

    def add(type, texts: [], count: nil, name: nil, readable: true)
      texts = texts.map { |text| text.to_s.strip }.reject(&:empty?)
      readable &&= texts.size <= MAX_TEXTS
      @items << Item.new(type: type, count: count, name: name,
                         texts: texts.first(MAX_TEXTS), readable: readable)
    end

    def node_texts(doc, local_name)
      doc.xpath("//*[local-name()=\"#{local_name}\"]").map(&:text)
    end

    def spreadsheet
      workbook = package.main_part
      sheets = package.xml(workbook).
               xpath('//*[local-name()="sheets"]/*[local-name()="sheet"]')
      check_sheet_limit!(sheets.size)
      shared = shared_strings(workbook)
      targets = package.relationships(workbook).to_h do |rel|
        [rel.id, rel.target]
      end
      sheets.each do |sheet|
        part = targets[relationship_id(sheet)]
        next unless part && package.include?(part)

        sheet_items(sheet, package.xml(part), shared)
      end
      pivot_caches(workbook)
      if package.names.any? { |name| name.match?(%r{\Axl/model/}i) }
        add('data_model', readable: false)
      end
      named_ranges(workbook)
      links = package.related(workbook, 'externalLink').size
      add('external_links', count: links) if links.positive?
    end

    def check_sheet_limit!(listed)
      named = package.names.count do |name|
        name.match?(ExcelMetadata::WORKSHEET_PATH)
      end
      return unless [listed, named].max > ExcelMetadata::MAX_SHEETS

      raise Refused, "more than #{ExcelMetadata::MAX_SHEETS} sheets"
    end

    def sheet_items(sheet, doc, shared)
      name = sheet['name'].to_s
      case sheet['state'].to_s
      when 'hidden', 'veryHidden'
        type = if sheet['state'] == 'veryHidden'
                 'very_hidden_sheet'
               else
                 'hidden_sheet'
               end
        add(type, name: name,
                  texts: cell_texts(doc.xpath('//*[local-name()="c"]'), shared))
      else
        rows = doc.xpath('//*[local-name()="sheetData"]/*[local-name()="row"]')
        hidden = rows.select { |row| on?(row['hidden']) }
        if hidden.any?
          cells = hidden.flat_map do |row|
            row.xpath('./*[local-name()="c"]').to_a
          end
          add('hidden_rows', name: name, count: hidden.size,
                             texts: cell_values(cells, shared))
        end
        ranges = hidden_columns(doc)
        return if ranges.empty?

        cells = (rows.to_a - hidden).flat_map do |row|
          columns_of(row).select do |index, _cell|
            ranges.any? { |first, last| index.between?(first, last) }
          end.map(&:last)
        end
        add('hidden_columns', name: name, count: ranges.size,
                              texts: cell_values(cells, shared))
      end
    end

    def sheet_parts(workbook)
      package.related(workbook, *SHEETS).map(&:target)
    end

    def relationship_id(node)
      node.attribute_nodes.find do |attribute|
        attribute.name == 'id' &&
          RELATIONSHIPS_NS.include?(attribute.namespace&.href)
      end&.value
    end

    def shared_strings(workbook)
      rel = package.related(workbook, 'sharedStrings').first
      return [] unless rel

      package.xml(rel.target).xpath('//*[local-name()="si"]').map do |item|
        item.xpath('./*[local-name()="t"] | ' \
                   './*[local-name()="r"]/*[local-name()="t"]').
          map(&:text).join
      end
    end

    # Text cells only: shared, inline and formula results stored as text.
    def cell_texts(cells, shared)
      cells.filter_map do |cell|
        case cell['t']
        when 's'
          shared_text(cell.at_xpath('./*[local-name()="v"]')&.text, shared)
        when 'inlineStr'
          cell.xpath('.//*[local-name()="t"]').map(&:text).join
        when 'str'
          cell.at_xpath('./*[local-name()="v"]')&.text
        end
      end
    end

    # Text, numeric and boolean cells (ignoring Excel formula errors t="e"),
    # so hidden rows/columns holding only numbers aren't treated as empty.
    def cell_values(cells, shared)
      cells.filter_map do |cell|
        case cell['t']
        when 's'
          shared_text(cell.at_xpath('./*[local-name()="v"]')&.text, shared)
        when 'inlineStr'
          cell.xpath('.//*[local-name()="t"]').map(&:text).join
        when 'str', nil, '', 'n', 'b'
          cell.at_xpath('./*[local-name()="v"]')&.text
        end
      end
    end

    def shared_text(raw, shared)
      return unless raw&.match?(/\A\d+\z/)

      index = raw.to_i
      shared[index] if index < shared.size
    end

    # [[zero-based column, cell], ...], following cells without a reference
    # on from the one before.
    def columns_of(row)
      index = -1
      row.xpath('./*[local-name()="c"]').map do |cell|
        index = cell['r'] ? column_index(cell['r']) : index + 1
        [index, cell]
      end
    end

    def column_index(reference)
      reference.to_s[/\A[A-Z]+/i].to_s.upcase.each_char.
        reduce(0) { |sum, char| (sum * 26) + (char.ord - 64) } - 1
    end

    def hidden_columns(doc)
      doc.xpath('//*[local-name()="cols"]/*[local-name()="col"]').
        filter_map do |col|
          next unless on?(col['hidden'])

          first = col['min'].to_i - 1
          [first, [col['max'].to_i - 1, first].max]
        end
    end

    def on?(value)
      %w[1 true].include?(value.to_s)
    end

    # Pivot caches still here are ones Tidy kept (something depends on them).
    def pivot_caches(workbook)
      caches = package.related(workbook, 'pivotCacheDefinition')
      return if caches.empty?

      texts = caches.flat_map do |rel|
        values = shared_items(package.xml(rel.target))
        package.related(rel.target, 'pivotCacheRecords').each do |records|
          values += shared_items(package.xml(records.target))
        end
        values
      end
      add('pivot_caches', count: caches.size, texts: texts)
    end

    def shared_items(doc)
      doc.xpath('//*[local-name()="s"]').map { |node| node['v'] }
    end

    def named_ranges(workbook)
      count = package.xml(workbook).xpath('//*[local-name()="definedName"]').
              count { |name| !name['name'].to_s.start_with?('_xlnm.') }
      add('named_ranges', count: count) if count.positive?
    end

    def document
      main = package.main_part
      styles = hidden_styles(main)
      stories = [main] + package.related(main, *STORIES).map(&:target)
      texts = stories.uniq.select { |part| package.xml_part?(part) }.
              flat_map { |part| vanished(package.xml(part), styles) }
      add('hidden_text', count: texts.size, texts: texts) if texts.any?
      package.related(main, 'glossaryDocument').each do |rel|
        glossary = package.xml(rel.target)
        found = node_texts(glossary, 't')
        next if found.join.strip.empty?

        parts = glossary.xpath('//*[local-name()="docPart"]').size
        add('building_blocks', count: [parts, 1].max, texts: found)
      end
    end

    def word_parts
      package.names.select do |name|
        package.content_type(name).to_s.include?('wordprocessingml') &&
          package.xml_part?(name)
      end
    end

    def hidden_styles(main)
      rel = package.related(main, 'styles').first
      return Set.new unless rel

      package.xml(rel.target).xpath('//*[local-name()="style"]').
        each_with_object(Set.new) do |style, hidden|
          vanish = style.at_xpath('./*[local-name()="rPr"]/' \
                                  '*[local-name()="vanish"]')
          hidden << attribute(style, 'styleId') if vanish && toggle?(vanish)
        end
    end

    # w:vanish on the run, or through its character or paragraph style: the
    # text of each such run.
    def vanished(doc, styles)
      doc.xpath('//*[local-name()="r"]').filter_map do |run|
        text = run.xpath('./*[local-name()="t"]').map(&:text).join
        next if text.strip.empty?

        vanish = run.at_xpath('./*[local-name()="rPr"]/' \
                              '*[local-name()="vanish"]')
        hidden = if vanish
                   toggle?(vanish)
                 else
                   style = run.at_xpath('./*[local-name()="rPr"]/' \
                                        '*[local-name()="rStyle"]')
                   paragraph = run.at_xpath(
                     'ancestor::*[local-name()="p"][1]/*[local-name()="pPr"]/' \
                     '*[local-name()="pStyle"]'
                   )
                   styles.include?(style && attribute(style, 'val')) ||
                     styles.include?(paragraph && attribute(paragraph, 'val'))
                 end
        text if hidden
      end
    end

    def toggle?(node)
      value = attribute(node, 'val')
      value.nil? || !%w[0 false off].include?(value)
    end

    def attribute(node, name)
      node.attribute_nodes.find { |found| found.name == name }&.value
    end

    def presentation
      deck = package.main_part
      size = package.xml(deck).at_xpath('//*[local-name()="sldSz"]')
      hidden = []
      off = []
      notes = []
      hidden_values = %w[0 false]
      package.related(deck, 'slide').each do |rel|
        slide = package.xml(rel.target)
        if hidden_values.include?(slide.root&.[]('show').to_s)
          hidden << node_texts(slide, 't')
        end
        placed = off_slide(slide, size)
        off << placed if placed.any?
        package.related(rel.target, 'notesSlide').each do |note|
          found = package.xml(note.target).
                  xpath('//*[local-name()="r"]/*[local-name()="t"]').map(&:text)
          notes << found unless found.join.strip.empty?
        end
      end
      add('hidden_slides', count: hidden.size, texts: hidden.flatten) if
        hidden.any?
      add('off_slide_text', count: off.size, texts: off.flatten) if off.any?
      add('speaker_notes', count: notes.size, texts: notes.flatten) if
        notes.any?
    end

    # The text of shapes whose centre is off the slide.
    def off_slide(slide, size)
      return [] unless size

      width = size['cx'].to_i
      height = size['cy'].to_i
      slide.xpath('//*[local-name()="spTree"]/*').flat_map do |shape|
        texts = shape.xpath('.//*[local-name()="t"]').map(&:text)
        next [] if texts.join.strip.empty?

        frame = shape.at_xpath(
          './*[local-name()="spPr" or local-name()="grpSpPr"]/' \
          '*[local-name()="xfrm"] | ./*[local-name()="xfrm"]'
        )
        offset = frame&.at_xpath('./*[local-name()="off"]')
        extent = frame&.at_xpath('./*[local-name()="ext"]')
        next [] unless offset && extent

        x = offset['x'].to_i + (extent['cx'].to_i / 2)
        y = offset['y'].to_i + (extent['cy'].to_i / 2)
        x.between?(0, width) && y.between?(0, height) ? [] : texts
      end
    end

    # A chart's own workbook is listed as the chart's data; other embedded
    # files as embedded files. An Office file inside is read for the text a
    # reader of it would see; anything else can't be read here.
    def embedded
      parts = package.names.select { |name| name.match?(%r{/embeddings/}i) }
      return if parts.empty?

      charts = package.names.select do |name|
        package.content_type(name).to_s.include?('drawingml.chart')
      end
      charts = charts.flat_map do |chart|
        package.related(chart, 'package').map(&:target)
      end
      chart_data = parts.select { |name| charts.include?(name) }
      others = parts - chart_data
      [['chart_data', chart_data],
       ['embedded_files', others]].each do |type, names|
        next if names.empty?

        texts = []
        readable = true
        names.each do |name|
          found = embedded_texts(name)
          if found
            texts.concat(found)
          else
            readable = false
          end
        end
        add(type, count: names.size, texts: texts, readable: readable)
      end
    end

    def embedded_texts(name)
      data = package.read(name)
      return unless OfficePackage.package?(data)

      inner = OfficePackage.read(data)
      return if inner.names.any? { |part| part.match?(%r{/embeddings/}i) }

      Hidden.new(inner).content_texts
    rescue Error
      nil
    end

    def macros
      found = package.names.any? do |name|
        File.basename(name).casecmp?('vbaProject.bin')
      end
      add('macros') if found
    end

    def title
      rel = package.related('', 'core-properties').first or return
      text = package.xml(rel.target).
             at_xpath('//*[local-name()="title"]')&.text.to_s.strip
      add('title', texts: [text]) unless text.empty?
    end

    def spreadsheet_content_texts
      workbook = package.main_part
      parts = sheet_parts(workbook)
      if parts.size > ExcelMetadata::MAX_SHEETS
        raise Refused, "more than #{ExcelMetadata::MAX_SHEETS} sheets"
      end

      shared = nil
      lookup = ->(index) do
        shared ||= stream_shared_strings(workbook)
        shared[index]
      end
      scanner = CellTextScanner.new(shared_lookup: lookup)
      parts.each do |part|
        ExcelMetadata.stream_xml(package, part, scanner)
      end
      scanner.texts
    end

    def stream_shared_strings(workbook)
      rel = package.related(workbook, 'sharedStrings').first
      return [] unless rel && package.include?(rel.target)

      scanner = SharedStringsTextScanner.new
      ExcelMetadata.stream_xml(package, rel.target, scanner)
      scanner.strings
    end

    # Streams xl/sharedStrings.xml into an array of strings with a cumulative
    # byte cap so large shared string tables stay bounded without a DOM.
    class SharedStringsTextScanner < Nokogiri::XML::SAX::Document
      attr_reader :strings

      def initialize
        super
        @strings = []
        @bytes = 0
        @depth = 0
        @si_depth = nil
        @in_r = false
        @in_t = false
        @buf = nil
      end

      def start_element_namespace(name, *)
        @depth += 1
        if @si_depth.nil?
          return unless name == 'si'

          @si_depth = @depth
          @in_r = false
          @in_t = false
          @buf = +''
        else
          enter_si_child(name, @depth - @si_depth)
        end
      end

      def characters(string)
        append_text(string)
      end

      def cdata_block(string)
        append_text(string)
      end

      def end_element_namespace(_name, *)
        leave_si(@depth - @si_depth) if @si_depth
        @depth -= 1
      end

      private

      def enter_si_child(name, rel)
        if rel == 1
          @in_t = true if name == 't'
          @in_r = true if name == 'r'
        elsif rel == 2 && @in_r && name == 't'
          @in_t = true
        end
      end

      def append_text(string)
        return unless @in_t && !string.empty?

        @bytes += string.bytesize
        if @bytes > MAX_SHARED_STRINGS_BYTES
          raise Refused, 'shared strings over the size limit'
        end

        @buf << string
      end

      def leave_si(rel)
        if rel.zero?
          @strings << @buf
          @si_depth = nil
          @in_r = false
          @in_t = false
          @buf = nil
        elsif rel == 1
          @in_t = false
          @in_r = false
        elsif rel == 2
          @in_t = false
        end
      end
    end

    # Streams text cells (t="s", t="inlineStr", t="str") across worksheets in
    # document order with a cumulative byte cap matching HiddenRisk::MAX_TEXT,
    # preserving adjacent cell order for cross-cell name checks.
    class CellTextScanner < Nokogiri::XML::SAX::Document
      TEXT_TYPES = %w[s inlineStr str].freeze

      attr_reader :texts

      def initialize(shared_lookup:)
        super()
        @shared_lookup = shared_lookup
        @texts = []
        @bytes = 0
        @depth = 0
        @cell_depth = nil
        @v_depth = nil
        @t_depth = nil
      end

      def start_element_namespace(name, attrs = [], *)
        @depth += 1
        if @cell_depth
          enter_cell_child(name)
        elsif name == 'c'
          start_cell(attrs)
        end
      end

      def characters(string)
        record_text(string)
      end

      def cdata_block(string)
        record_text(string)
      end

      def end_element_namespace(_name, *)
        leave_element(@depth)
        @depth -= 1
      end

      private

      def leave_element(depth)
        return @v_depth = nil if depth == @v_depth
        return @t_depth = nil if depth == @t_depth

        finish_cell if depth == @cell_depth
      end

      def start_cell(attrs)
        type = cell_type(attrs)
        return unless TEXT_TYPES.include?(type)

        @cell_depth = @depth
        @cell_type = type
        @v_seen = false
        @buf = nil
        @v_digits = false
        @v_digits_valid = true
        @v_has_digit = false
        @v_index = 0
      end

      def cell_type(attrs)
        attrs.each do |attr|
          next unless attr.prefix.nil? && attr.uri.nil?
          return attr.value if attr.localname == 't'
        end
        nil
      end

      def enter_cell_child(name)
        if @cell_type == 'inlineStr'
          if name == 't'
            @t_depth ||= @depth
            @buf ||= +''
          end
        elsif @depth == @cell_depth + 1 && name == 'v' && !@v_seen
          @v_seen = true
          @v_depth = @depth
          @v_digits = (@cell_type == 's')
          @buf = +'' unless @v_digits
        end
      end

      def record_text(string)
        return if string.empty?

        if @v_depth && @v_digits
          accumulate_digits(string)
        elsif @v_depth || @t_depth
          append_cell_text(string)
        end
      end

      def accumulate_digits(string)
        return unless @v_digits_valid

        string.each_byte do |byte|
          if byte >= 48 && byte <= 57
            @v_has_digit = true
            if @v_index <= ExcelMetadata::MAX_SHARED_INDEX
              @v_index = (@v_index * 10) + (byte - 48)
            end
          else
            @v_digits_valid = false
            break
          end
        end
      end

      def append_cell_text(string)
        if @bytes + @buf.bytesize + string.bytesize > MAX_CONTENT_TEXT_BYTES
          raise Refused, 'too much cell text'
        end

        @buf << string
      end

      def finish_cell
        value = if @cell_type == 's'
                  @shared_lookup.call(@v_index) if @v_digits_valid &&
                                                   @v_has_digit
                else
                  @buf
                end
        keep(value)
        @cell_depth = nil
        @buf = nil
        @v_digits = false
      end

      def keep(value)
        return if value.nil?

        text = value.to_s
        @bytes += text.bytesize
        raise Refused, 'too much cell text' if @bytes > MAX_CONTENT_TEXT_BYTES

        @texts << text
      end
    end
  end
end
