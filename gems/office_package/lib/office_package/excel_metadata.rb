# frozen_string_literal: true

require 'office_package'
require 'office_package/package'
require 'office_package/compound_file'

module OfficePackage
  ##
  # Counts hidden-data signals in an Excel workbook (.xlsx/.xlsm/.xltx/.xltm)
  # using OfficePackage's hardened ZIP and lazy XML readers, without hydrating
  # every cell into Ruby objects.
  #
  # - Ignores Excel error cells (t="e", such as #REF!, #N/A, #DIV/0!), so a
  #   hidden row or column holding only formula errors isn't counted as filled.
  # - Ignores Excel's built-in defined names (_xlnm.Print_Area, etc.).
  # - Deduplicates overlapping hidden column ranges and clamps to 1..16_384.
  # - EmbeddedScanner inspects /embeddings/* parts (up to depth 2) in any Word,
  #   PowerPoint or Excel package for embedded spreadsheets and legacy .xls
  #   compound files.
  class ExcelMetadata
    MAX_COLUMN = 16_384
    MAX_SHEETS = 200
    MAX_TOTAL = 500 * 1024 * 1024
    MAX_EMBEDDED_DEPTH = 2
    MAX_EMBEDDED_PACKAGES = 50
    MAX_EMBEDDED_XLS = 10
    MAX_EMBEDDED_TOTAL = 50 * 1024 * 1024
    MAX_EMBEDDED_DOM = MAX_PART
    MAX_SHARED_INDEX = 100_000_000
    DOCTYPE_OVERLAP = DOCTYPE_MARKERS.map(&:bytesize).max
    WORKSHEET_PATH = %r{\Axl/worksheets/[^/]+\.xml\z}i
    WORKBOOK_STREAMS = %r{(?:\A|/)(?:Workbook|Book)\z}i
    OLE10_NATIVE_STREAM = %r{(?:\A|/)\x01Ole10Native\z}i
    SPREADSHEET_EXT = /\.(?:xls|xlsx|xlsm|xltx|xltm|xlsb)\z/i
    EMBEDDING_REL_KINDS = %w[package oleobject embeddedobject].freeze
    EMBEDDED_OFFICE_EXT =
      /\.(?:xls|xlsx|xlsm|xltx|xltm|xlsb|docx|docm|pptx|pptm)\z/i
    EMBEDDED_CONTENT_TYPE =
      /spreadsheetml|wordprocessingml|presentationml|ms-excel|ms-word|
       ms-powerpoint|oleobject|ole-storage|vnd\.openxmlformats-package/xi

    def self.limits
      OfficePackage.limits.merge(total: MAX_TOTAL)
    end

    def self.call(bytes)
      from_package(OfficePackage.read(bytes, limits: limits))
    end

    def self.from_package(package)
      new(package).to_h
    end

    def self.embedded(bytes, &block)
      if bytes.b.start_with?(COMPOUND_FILE_MAGIC)
        return EmbeddedScanner.new(nil).scan_ole2(bytes, &block)
      end

      embedded_in_package(OfficePackage.read(bytes, limits: limits), &block)
    end

    def self.embedded_in_package(package, &block)
      EmbeddedScanner.new(package).scan(&block)
    end

    def self.column_index(reference)
      letters = reference.to_s[/\A[A-Za-z]{1,4}/]
      return 0 unless letters && letters.length <= 3

      letters.upcase.each_char.
        reduce(0) { |sum, char| (sum * 26) + (char.ord - 64) }
    end

    def self.merge_ranges(ranges)
      ranges.sort.each_with_object([]) do |(first, last), merged|
        if merged.empty? || first > merged.last[1] + 1
          merged << [first, last]
        elsif last > merged.last[1]
          merged.last[1] = last
        end
      end
    end

    def self.stream_xml(package, part, handler)
      parser = Nokogiri::XML::SAX::PushParser.new(handler)
      parser.options |= Nokogiri::XML::ParseOptions::NONET
      tail = +''.b
      package.each_chunk(part) do |chunk|
        window = tail.empty? ? chunk : (tail + chunk)
        if OfficePackage.doctype?(window)
          raise Refused, 'a part that declares a DOCTYPE'
        end

        tail = if window.bytesize > DOCTYPE_OVERLAP
                 window.byteslice(-DOCTYPE_OVERLAP, DOCTYPE_OVERLAP)
               else
                 window.dup
               end
        parser << chunk
      end
      parser.finish
    rescue Nokogiri::XML::SyntaxError
      raise Refused, 'a part that is not well-formed XML'
    end

    def initialize(package)
      @package = package
      @shared = nil
      @verified = Set.new
      unless @package.kind == :spreadsheet && @package.main_part
        raise NotPackage, 'not a spreadsheet'
      end

      @workbook_part = @package.main_part
      @workbook_xml = @package.xml(@workbook_part)
      @verified << CONTENT_TYPES.downcase
      @verified << PACKAGE_RELS.downcase
      @verified << @workbook_part.downcase
    end

    def to_h
      sheets = sheet_counts
      verify_unread_entries!
      {
        data_model: data_model,
        external_links: external_links,
        hidden_columns: sheets[:hidden_columns],
        hidden_rows: sheets[:hidden_rows],
        hidden_sheets: sheets[:hidden_sheets],
        named_ranges: named_ranges,
        pivot_cache: pivot_cache
      }
    end

    private

    def data_model
      @package.names.count { |name| name.match?(%r{\Axl/model/}i) }
    end

    def external_links
      @workbook_xml.xpath(
        '//*[local-name()="externalReferences"]/' \
        '*[local-name()="externalReference"]'
      ).size
    end

    def pivot_cache
      @workbook_xml.xpath(
        '//*[local-name()="pivotCaches"]/*[local-name()="pivotCache"]'
      ).size
    end

    def named_ranges
      @workbook_xml.xpath(
        '//*[local-name()="definedNames"]/*[local-name()="definedName"]'
      ).count { |node| !node['name'].to_s.start_with?('_xlnm.') }
    end

    def sheet_counts
      sheets = sheet_nodes
      check_sheet_limit!(sheets.size)
      totals = { hidden_sheets: 0, hidden_rows: 0, hidden_columns: 0 }
      rels = @package.relationships(@workbook_part).to_h { |rel| [rel.id, rel] }
      seen = Set.new
      sheets.each do |sheet|
        totals[:hidden_sheets] += 1 if hidden_sheet?(sheet)
        rel = rels[relationship_id(sheet)]
        next unless worksheet_part?(rel) && seen.add?(rel.target)

        add_worksheet_counts(totals, rel.target)
      end
      totals
    end

    def check_sheet_limit!(listed)
      named = @package.names.count { |name| name.match?(WORKSHEET_PATH) }
      return unless [listed, named].max > MAX_SHEETS

      raise Refused, "more than #{MAX_SHEETS} sheets"
    end

    def sheet_nodes
      @workbook_xml.xpath('//*[local-name()="sheets"]/*[local-name()="sheet"]')
    end

    def hidden_sheet?(sheet)
      state = sheet['state'].to_s
      !state.empty? && state != 'visible'
    end

    def worksheet_part?(rel)
      rel && rel.kind == 'worksheet' &&
        @package.include?(rel.target) && @package.xml_part?(rel.target)
    end

    def add_worksheet_counts(totals, part)
      lookup = method(:shared_string_non_empty?)
      scanner = WorksheetScanner.new(shared_lookup: lookup)
      stream_xml(part, scanner)
      totals[:hidden_rows] += scanner.hidden_rows
      if scanner.cols_after_sheet_data?
        rescan = WorksheetScanner.new(
          shared_lookup: lookup,
          preset_hidden_cols: scanner.hidden_column_map
        )
        stream_xml(part, rescan)
        totals[:hidden_columns] += rescan.hidden_columns
      else
        totals[:hidden_columns] += scanner.hidden_columns
      end
    end

    def shared_string_non_empty?(index)
      @shared ||= load_shared_strings
      @shared[index] == true
    end

    def load_shared_strings
      rel = @package.related(@workbook_part, 'sharedStrings').first
      return [] unless rel && @package.include?(rel.target)

      scanner = SharedStringsScanner.new
      stream_xml(rel.target, scanner)
      scanner.non_empty
    end

    def stream_xml(part, handler)
      self.class.stream_xml(@package, part, handler)
      @verified << part.downcase
    end

    def verify_unread_entries!
      @package.archive.entries.each do |entry|
        next if entry.directory? || @verified.include?(entry.name.downcase)

        @package.archive.each_chunk(entry) { nil }
        @verified << entry.name.downcase
      end
    end

    def relationship_id(node)
      node.attribute_nodes.find do |attribute|
        attribute.name == 'id' &&
          RELATIONSHIPS_NS.include?(attribute.namespace&.href)
      end&.value
    end

    # Streams xl/sharedStrings.xml into a boolean array marking each <si> that
    # carries non-empty text in ./t or ./r/t (ignoring phonetic <rPh> runs).
    class SharedStringsScanner < Nokogiri::XML::SAX::Document
      attr_reader :non_empty

      def initialize
        super
        @non_empty = []
        @depth = 0
        @si_depth = nil
        @in_r = false
        @in_t = false
        @has_text = false
      end

      def start_element_namespace(name, *)
        @depth += 1
        if @si_depth.nil?
          return unless name == 'si'

          @si_depth = @depth
          @has_text = false
          @in_r = false
          @in_t = false
        else
          enter_si_child(name, @depth - @si_depth)
        end
      end

      def characters(string)
        @has_text = true if @in_t && !string.empty?
      end

      def cdata_block(string)
        @has_text = true if @in_t && !string.empty?
      end

      def end_element_namespace(_name, _prefix = nil, _uri = nil)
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

      def leave_si(rel)
        if rel.zero?
          @non_empty << @has_text
          @si_depth = nil
          @in_r = false
          @in_t = false
        elsif rel == 1
          @in_t = false
          @in_r = false
        elsif rel == 2
          @in_t = false
        end
      end
    end

    # Streams a worksheet XML part in O(1) memory, counting non-empty hidden
    # rows and non-empty hidden columns without building a libxml2 DOM.
    class WorksheetScanner < Nokogiri::XML::SAX::Document
      attr_reader :hidden_rows

      def initialize(shared_lookup:, preset_hidden_cols: nil)
        super()
        @shared_lookup = shared_lookup
        @hidden_rows = 0
        @filled_cols = Set.new
        @col_ranges = []
        @depth = 0
        @cols_depth = nil
        @sheet_data_depth = nil
        @row_depth = nil
        @cell_depth = nil
        @v_depth = nil
        @t_depth = nil
        @seen_sheet_data = false
        @cols_after_sheet_data = false
        @in_hidden_row = false
        @row_filled = false
        @column = 0
        init_hidden_cols(preset_hidden_cols)
      end

      def hidden_columns
        @filled_cols.size
      end

      def cols_after_sheet_data?
        @cols_after_sheet_data
      end

      def hidden_column_map
        return [nil, 0] if @col_ranges.empty?

        hidden = Array.new(MAX_COLUMN + 1, false)
        total = 0
        ExcelMetadata.merge_ranges(@col_ranges).each do |first, last|
          hidden.fill(true, first..last)
          total += (last - first + 1)
        end
        [hidden, total]
      end

      def start_element_namespace(name, attrs = [], *)
        @depth += 1
        if @row_depth
          if @cell_depth
            enter_cell_child(name)
          elsif @depth == @row_depth + 1 && name == 'c'
            start_cell(attrs) if inspect_cells?
          end
        else
          enter_outer(name, attrs)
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
        return finish_cell if depth == @cell_depth
        return finish_row if depth == @row_depth

        @sheet_data_depth = nil if depth == @sheet_data_depth
        @cols_depth = nil if depth == @cols_depth
      end

      def init_hidden_cols(preset)
        if preset
          @hidden_cols, @hidden_col_total = preset
          @has_unfilled_hidden_cols = @hidden_col_total.positive?
          @skip_rows = true
        else
          @hidden_cols = nil
          @hidden_col_total = 0
          @has_unfilled_hidden_cols = false
          @skip_rows = false
        end
      end

      def inspect_cells?
        @has_unfilled_hidden_cols || (@in_hidden_row && !@row_filled)
      end

      def enter_outer(name, attrs)
        case name
        when 'row'
          start_row(attrs) if direct_child?(@sheet_data_depth)
        when 'col'
          record_col(attrs) if !@skip_rows && direct_child?(@cols_depth)
        when 'sheetData'
          enter_sheet_data if @sheet_data_depth.nil?
        when 'cols'
          @cols_depth ||= @depth
        end
      end

      def direct_child?(parent_depth)
        parent_depth && @depth == parent_depth + 1
      end

      def enter_sheet_data
        @sheet_data_depth = @depth
        @seen_sheet_data = true
        return if @skip_rows || @hidden_cols || @col_ranges.empty?

        @hidden_cols, @hidden_col_total = hidden_column_map
        @has_unfilled_hidden_cols = @hidden_col_total.positive?
      end

      def start_row(attrs)
        @row_depth = @depth
        @column = 0
        @row_filled = false
        @in_hidden_row = !@skip_rows && hidden_attr?(attrs)
      end

      def hidden_attr?(attrs)
        attrs.any? do |attr|
          unqualified?(attr) && attr.localname == 'hidden' &&
            (attr.value == '1' || attr.value == 'true')
        end
      end

      def record_col(attrs)
        hidden = false
        first = nil
        last = nil
        attrs.each do |attr|
          next unless unqualified?(attr)

          case attr.localname
          when 'hidden'
            hidden = attr.value == '1' || attr.value == 'true'
          when 'min' then first = attr.value
          when 'max' then last = attr.value
          end
        end
        return unless hidden

        lo = first.to_i.clamp(1, MAX_COLUMN)
        hi = last.to_i.clamp(0, MAX_COLUMN)
        return unless lo <= hi

        @col_ranges << [lo, hi]
        @cols_after_sheet_data = true if @seen_sheet_data
      end

      def start_cell(attrs)
        ref, type = cell_attrs(attrs)
        if @has_unfilled_hidden_cols
          @column = ref ? ExcelMetadata.column_index(ref) : @column + 1
        end
        want_row = @in_hidden_row && !@row_filled
        want_col = want_hidden_column?
        return unless (want_row || want_col) && type != 'e'

        @cell_depth = @depth
        @want_row = want_row
        @want_col = want_col
        @cell_type = type
        @v_seen = false
        @v_digits = false
        @v_digits_valid = true
        @v_has_digit = false
        @v_index = 0
        @cell_non_empty = false
      end

      def cell_attrs(attrs)
        ref = nil
        type = nil
        attrs.each do |attr|
          next unless unqualified?(attr)

          case attr.localname
          when 'r' then ref = attr.value
          when 't' then type = attr.value
          end
        end
        [ref, type]
      end

      def unqualified?(attr)
        attr.prefix.nil? && attr.uri.nil?
      end

      def want_hidden_column?
        @has_unfilled_hidden_cols && @hidden_cols[@column] &&
          !@filled_cols.include?(@column)
      end

      def enter_cell_child(name)
        if @cell_type == 'inlineStr'
          @t_depth ||= @depth if name == 't'
        elsif @depth == @cell_depth + 1 && name == 'v' && !@v_seen
          @v_seen = true
          @v_depth = @depth
          @v_digits = (@cell_type == 's')
        end
      end

      def record_text(string)
        return if string.empty?

        if @v_depth
          if @v_digits
            accumulate_digits(string)
          else
            @cell_non_empty = true
          end
        elsif @t_depth
          @cell_non_empty = true
        end
      end

      def accumulate_digits(string)
        return unless @v_digits_valid

        string.each_byte do |byte|
          if byte >= 48 && byte <= 57
            @v_has_digit = true
            if @v_index <= MAX_SHARED_INDEX
              @v_index = (@v_index * 10) + (byte - 48)
            end
          else
            @v_digits_valid = false
            break
          end
        end
      end

      def finish_cell
        filled = @cell_type == 's' ? shared_filled? : @cell_non_empty
        if filled
          @row_filled = true if @want_row
          if @want_col
            @filled_cols << @column
            @has_unfilled_hidden_cols = @filled_cols.size < @hidden_col_total
          end
        end
        @cell_depth = nil
        @v_digits = false
      end

      def shared_filled?
        return false unless @v_digits_valid && @v_has_digit

        @shared_lookup.call(@v_index)
      end

      def finish_row
        @hidden_rows += 1 if @in_hidden_row && @row_filled
        @row_depth = nil
        @in_hidden_row = false
        @row_filled = false
      end
    end

    # Walks embedded parts (in /embeddings/, linked by internal embedding
    # relationships, or carrying Office/OLE types) inside any Office package
    # up to MAX_EMBEDDED_DEPTH, probing embedded OOXML spreadsheets (including
    # modern workbooks stored inside OLE2 Package streams) and yielding
    # embedded legacy .xls payloads for LibreOffice conversion.
    class EmbeddedScanner
      def initialize(package)
        @package = package
        @spreadsheets = []
        @errors = []
        @ooxml_count = 0
        @xls_count = 0
        @total_bytes = 0
        @read_bytes = 0
        @dom_bytes = 0
        @capped = false
      end

      def scan(&block)
        walk(@package, prefix: nil, depth: 0, &block)
        result
      end

      def scan_ole2(bytes, &block)
        inspect_ole2(bytes, 'package', 0, &block)
        result
      end

      private

      def result
        { spreadsheets: @spreadsheets, errors: @errors }
      end

      def stopped?
        @capped || @errors.size >= MAX_EMBEDDED_PACKAGES
      end

      def record_error(part, message)
        return if @errors.size >= MAX_EMBEDDED_PACKAGES

        @errors << { part: part, error: message }
      end

      def walk(package, prefix:, depth:, &block)
        return if stopped?

        parts = candidate_parts(package)
        return if parts.empty?

        if depth >= MAX_EMBEDDED_DEPTH
          record_error(prefix || parts.first,
                       'embedded files nested too deeply')
          return
        end

        parts.each do |part|
          break if stopped?

          full = prefix ? "#{prefix}/#{part}" : part
          inspect_part(package, part, full, depth, &block)
        end
      end

      def candidate_parts(package)
        seen = Set.new
        found = []
        add = ->(part) do
          return if skipped_meta_part?(part)

          found << part if seen.add?(part.downcase)
        end
        package.names.each do |part|
          add.call(part) if embedded_part_name?(package, part)
        end
        relationship_targets(package).each(&add)
        found
      end

      def skipped_meta_part?(part)
        part.nil? || part.match?(%r{\A__MACOSX/}i) ||
          part.match?(%r{(?:\A|/)_rels/}i) || part.casecmp?(CONTENT_TYPES)
      end

      def embedded_part_name?(package, part)
        return true if part.match?(%r{(?:\A|/)embeddings/}i)
        return false if package.xml_part?(part)

        part.match?(EMBEDDED_OFFICE_EXT) ||
          package.content_type(part).to_s.match?(EMBEDDED_CONTENT_TYPE)
      end

      def relationship_targets(package)
        targets = []
        ([''] + package.names).each do |source|
          break if stopped?
          next if source.match?(%r{\A__MACOSX/}i)

          collect_relationships(package, source, targets)
        end
        targets
      end

      def collect_relationships(package, source, targets)
        rels = package.rels_name(source)
        return unless package.include?(rels)

        size = package.size(rels)
        if @dom_bytes + size > MAX_EMBEDDED_DOM
          return cap!(rels, 'too much relationship XML')
        end

        @dom_bytes += size
        package.relationships(source).each do |rel|
          next if rel.external || !package.include?(rel.target)
          next unless embedding_relationship?(package, rel)

          targets << rel.target
        end
      rescue OfficePackage::Error => e
        record_error(rels, e.message)
      end

      def embedding_relationship?(package, rel)
        return true if EMBEDDING_REL_KINDS.include?(rel.kind.downcase)
        return false if package.xml_part?(rel.target)

        package.content_type(rel.target).to_s.match?(EMBEDDED_CONTENT_TYPE)
      end

      def inspect_part(package, part, full, depth, &block)
        size = package.size(part)
        if @read_bytes + size > MAX_EMBEDDED_TOTAL
          return cap!(full, 'too much embedded data')
        end

        @read_bytes += size
        data = package.read(part)
        if OfficePackage.package?(data)
          inspect_ooxml(data, full, depth, &block)
        elsif data.b.start_with?(COMPOUND_FILE_MAGIC)
          inspect_ole2(data, full, depth, &block)
        end
      rescue OfficePackage::Error => e
        record_error(full, e.message)
      end

      def inspect_ooxml(data, full, depth, &block)
        if @ooxml_count >= MAX_EMBEDDED_PACKAGES ||
           @total_bytes + data.bytesize > MAX_EMBEDDED_TOTAL
          return cap!(full)
        end

        @ooxml_count += 1
        @total_bytes += data.bytesize
        inner = OfficePackage.read(data)
        if inner.kind == :spreadsheet
          @spreadsheets << { part: full,
                             counts: ExcelMetadata.from_package(inner) }
        end
        walk(inner, prefix: full, depth: depth + 1, &block)
      rescue OfficePackage::Error => e
        record_error(full, e.message)
      end

      def inspect_ole2(data, full, depth, &block)
        return if stopped?

        file = CompoundFile.new(data)
        if file.encrypted?
          record_error(full, 'encrypted Office document')
          return
        end
        yield_legacy_xls(data, full, &block) if workbook_ole2?(file)
        inspect_ole2_streams(file, full, depth, &block)
      rescue OfficePackage::Error => e
        record_error(full, e.message)
      end

      def inspect_ole2_streams(file, full, depth, &block)
        file.streams.each do |stream_path, stream|
          break if stopped?

          target = "#{full}/#{stream_path}"
          if OfficePackage.package?(stream)
            inspect_ooxml(stream, target, depth, &block)
          elsif stream.b.start_with?(COMPOUND_FILE_MAGIC)
            inspect_nested_ole2(stream, target, depth, &block)
          elsif stream_path.match?(OLE10_NATIVE_STREAM)
            inspect_ole10_native(stream, target, depth, &block)
          end
        end
      end

      def inspect_ole10_native(stream, target, depth, &block)
        label, payload = parse_ole10_native(stream.b)
        if payload
          if OfficePackage.package?(payload)
            inspect_ooxml(payload, target, depth, &block)
          elsif payload.start_with?(COMPOUND_FILE_MAGIC)
            inspect_nested_ole2(payload, target, depth, &block)
          end
        elsif label&.match?(EMBEDDED_OFFICE_EXT)
          record_error(target, 'unreadable embedded Office file')
        end
      end

      def parse_ole10_native(data)
        return [nil, nil] if data.bytesize < 10

        _total, flags = data.unpack('Vv')
        return [nil, nil] unless flags == 2

        label, pos = read_cstr(data, 6)
        return [nil, nil] unless label

        _path, pos = read_cstr(data, pos)
        return [label, nil] unless pos && pos + 8 <= data.bytesize

        cmd_len = data.unpack1("@#{pos + 4}V")
        pos += 8 + cmd_len
        return [label, nil] if pos + 4 > data.bytesize

        size = data.unpack1("@#{pos}V")
        pos += 4
        return [label, nil] if size.zero? || pos + size > data.bytesize

        [label, data.byteslice(pos, size)]
      end

      def read_cstr(data, offset)
        return [nil, nil] if offset >= data.bytesize

        nul = data.index("\0".b, offset)
        return [nil, nil] unless nul

        [data.byteslice(offset, nul - offset), nul + 1]
      end

      def inspect_nested_ole2(stream, target, depth, &block)
        if depth + 1 >= MAX_EMBEDDED_DEPTH
          record_error(target, 'embedded files nested too deeply')
          return
        end
        if @ooxml_count >= MAX_EMBEDDED_PACKAGES ||
           @total_bytes + stream.bytesize > MAX_EMBEDDED_TOTAL
          return cap!(target)
        end

        @ooxml_count += 1
        @total_bytes += stream.bytesize
        inspect_ole2(stream, target, depth + 1, &block)
      end

      def workbook_ole2?(file)
        file.streams.any? { |name, _| name.match?(WORKBOOK_STREAMS) }
      end

      def yield_legacy_xls(data, full)
        if @xls_count >= MAX_EMBEDDED_XLS ||
           @total_bytes + data.bytesize > MAX_EMBEDDED_TOTAL
          return cap!(full)
        end

        @xls_count += 1
        @total_bytes += data.bytesize
        yield full, data if block_given?
      end

      def cap!(full, message = 'too many embedded spreadsheets')
        return if @capped

        @capped = true
        record_error(full, message)
      end
    end
  end
end
