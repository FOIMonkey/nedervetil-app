# Pure-Ruby MS-OXTNEF attachment extractor (loads without Rails).
# Extracts attached files from winmail.dat streams without parsing message
# bodies or RTF, enforcing explicit bounds on every header, count and slice.
module MailHandler
  # Raised when a TNEF stream is malformed, truncated, or exceeds limits.
  class TNEFParsingError < StandardError
  end

  # Extracts file attachments from a Microsoft TNEF (winmail.dat) byte stream.
  module Tnef
    # Raised when a structurally valid TNEF stream contains no attachments.
    class Empty < TNEFParsingError
    end

    SIGNATURE = 0x223E9F78
    HEADER_BYTES = 6
    ATTRIBUTE_HEADER_BYTES = 9
    LVL_MESSAGE = 1
    LVL_ATTACHMENT = 2

    ATT_ATTACH_DATA = 0x800F
    ATT_ATTACH_TITLE = 0x8010
    ATT_ATTACH_TRANSPORT_FILENAME = 0x9001
    ATT_ATTACH_RENDDATA = 0x9002
    ATT_ATTACHMENT = 0x9005
    ATT_OEM_CODEPAGE = 0x9007

    DEFAULT_MAX_FILES = 500
    DEFAULT_MAX_BYTES = 512 * 1024 * 1024

    MAX_ATTRIBUTES = 10_000
    MAX_MAPI_PROPS = 10_000
    MAX_TOTAL_MAPI_PROPS = 50_000
    MAX_MAPI_VALUES = 10_000
    MAX_TOTAL_MAPI_VALUES = 100_000
    MAX_FILENAME_BYTES = 255
    MAX_RAW_FILENAME_BYTES = 4096
    UNSAFE_FILENAME_CHARS =
      /[[:cntrl:]\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]/

    CODEPAGES = {
      437 => Encoding::IBM437,
      737 => Encoding::CP737,
      775 => Encoding::CP775,
      850 => Encoding::CP850,
      852 => Encoding::CP852,
      855 => Encoding::CP855,
      857 => Encoding::CP857,
      860 => Encoding::CP860,
      861 => Encoding::CP861,
      862 => Encoding::CP862,
      863 => Encoding::CP863,
      864 => Encoding::CP864,
      865 => Encoding::CP865,
      866 => Encoding::CP866,
      869 => Encoding::CP869,
      874 => Encoding::CP874,
      932 => Encoding::Windows_31J,
      936 => Encoding::GBK,
      949 => Encoding::CP949,
      950 => Encoding::Big5,
      1250 => Encoding::Windows_1250,
      1251 => Encoding::Windows_1251,
      1252 => Encoding::Windows_1252,
      1253 => Encoding::Windows_1253,
      1254 => Encoding::Windows_1254,
      1255 => Encoding::Windows_1255,
      1256 => Encoding::Windows_1256,
      1257 => Encoding::Windows_1257,
      28_591 => Encoding::ISO_8859_1,
      28_592 => Encoding::ISO_8859_2,
      28_595 => Encoding::ISO_8859_5,
      28_597 => Encoding::ISO_8859_7,
      28_599 => Encoding::ISO_8859_9,
      28_605 => Encoding::ISO_8859_15,
      65_001 => Encoding::UTF_8
    }.freeze

    module_function

    # Returns [{ content: String (ASCII-8BIT), filename: String (UTF-8) }],
    # sorted by filename. Raises TNEFParsingError (or Tnef::Empty) on failure.
    def extract(content, max_files: DEFAULT_MAX_FILES,
                max_bytes: DEFAULT_MAX_BYTES)
      Parser.new(content, max_files: max_files, max_bytes: max_bytes).extract
    end

    def decode_ansi(bytes, encoding)
      raw = bytes.to_s.b
      nul = raw.byteindex("\0".b)
      text = nul ? raw.byteslice(0, nul) : raw
      return '' if text.empty?

      encoding ||= undeclared_encoding(text)
      text.dup.force_encoding(encoding).
        encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
    rescue Encoding::ConverterNotFoundError
      text.dup.force_encoding(Encoding::Windows_1252).
        encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
    end

    def undeclared_encoding(text)
      if text.dup.force_encoding(Encoding::UTF_8).valid_encoding?
        Encoding::UTF_8
      else
        Encoding::Windows_1252
      end
    end

    def decode_unicode(bytes)
      raw = bytes.to_s.b
      even = raw.bytesize & ~1
      return '' if even.zero?

      limit = utf16le_nul_offset(raw, even)
      return '' if limit.zero?

      raw.byteslice(0, limit).dup.force_encoding(Encoding::UTF_16LE).
        encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
    end

    def utf16le_nul_offset(raw, even)
      offset = 0
      while offset < even
        return offset if raw.getbyte(offset).zero? &&
                         raw.getbyte(offset + 1).zero?

        offset += 2
      end
      even
    end

    # Bounds-checked parser for attachment-level MAPI property lists (0x9005).
    class MapiProperties
      MV_FLAG = 0x1000
      MNID_ID = 0
      MNID_STRING = 1

      PT_OBJECT = 0x000D
      PT_STRING8 = 0x001E
      PT_UNICODE = 0x001F
      PT_BINARY = 0x0102
      VARIABLE_TYPES = [PT_OBJECT, PT_STRING8, PT_UNICODE, PT_BINARY].freeze

      SCALAR_SIZES = {
        0x0000 => 0,  # PT_UNSPECIFIED
        0x0001 => 0,  # PT_NULL
        0x0002 => 4,  # PT_SHORT (padded to 4 in TNEF)
        0x0003 => 4,  # PT_LONG
        0x0004 => 4,  # PT_FLOAT
        0x0005 => 8,  # PT_DOUBLE
        0x0006 => 8,  # PT_CURRENCY
        0x0007 => 8,  # PT_APPTIME
        0x000A => 4,  # PT_ERROR
        0x000B => 4,  # PT_BOOLEAN (padded to 4 in TNEF)
        0x0014 => 8,  # PT_I8
        0x0040 => 8,  # PT_SYSTIME
        0x0048 => 16  # PT_CLSID
      }.freeze

      # Per MS-OXTNEF §2.1.3.4, each fixed-width multivalued element is padded
      # to a 4-byte boundary (16-bit PT_SHORT / PT_BOOLEAN occupy 4 bytes each).
      MV_SIZES = {
        0x0002 => 4, 0x0003 => 4, 0x0004 => 4, 0x0005 => 8, 0x0006 => 8,
        0x0007 => 8, 0x000A => 4, 0x000B => 4, 0x0014 => 8, 0x0040 => 8,
        0x0048 => 16
      }.freeze

      PR_DISPLAY_NAME = 0x3001
      PR_ATTACH_DATA = 0x3701
      PR_ATTACH_FILENAME = 0x3704
      PR_ATTACH_LONG_FILENAME = 0x3707
      WANTED_IDS = [
        PR_DISPLAY_NAME, PR_ATTACH_DATA,
        PR_ATTACH_FILENAME, PR_ATTACH_LONG_FILENAME
      ].freeze

      attr_reader :property_count, :value_count

      def initialize(buf, encoding:, max_props: MAX_MAPI_PROPS,
                     max_values: MAX_TOTAL_MAPI_VALUES)
        @buf = buf
        @encoding = encoding
        @max_props = [max_props, MAX_MAPI_PROPS].min
        @max_values = max_values
        @pos = 0
        @property_count = 0
        @value_count = 0
        @result = {}
      end

      def parse
        count = read_uint32('truncated MAPI property list')
        if count > @max_props || (count * 4) > remaining
          fail_parse('invalid MAPI property count')
        end

        @property_count = count
        count.times { read_property }
        @result
      end

      private

      def remaining
        @buf.bytesize - @pos
      end

      def read_uint32(message)
        fail_parse(message) if remaining < 4

        value = @buf.unpack1('V', offset: @pos)
        @pos += 4
        value
      end

      def read_property
        fail_parse('truncated MAPI property header') if remaining < 4

        prop_type, prop_id = @buf.unpack('vv', offset: @pos)
        @pos += 4
        skip_named_property if prop_id >= 0x8000
        read_value(prop_type, prop_id)
      end

      def skip_named_property
        fail_parse('truncated MAPI named property') if remaining < 20

        kind = @buf.unpack1('V', offset: @pos + 16)
        @pos += 20
        case kind
        when MNID_ID
          read_uint32('truncated MAPI named property id')
        when MNID_STRING
          skip_named_string
        else
          fail_parse("invalid MAPI named property kind #{kind}")
        end
      end

      def skip_named_string
        name_len = read_uint32('truncated MAPI named property length')
        fail_parse('empty MAPI named property name') if name_len.zero?

        advance_padded(name_len, 'truncated MAPI named property name')
      end

      def read_value(prop_type, prop_id)
        base = prop_type & ~MV_FLAG
        mv = (prop_type & MV_FLAG) != 0
        if VARIABLE_TYPES.include?(base)
          return read_variable_values(base, prop_id)
        end
        return skip_mv_scalars(base) if mv

        skip_scalar(base)
      end

      def skip_scalar(base)
        size = SCALAR_SIZES.fetch(base) do
          fail_parse("unsupported MAPI property type 0x#{base.to_s(16)}")
        end
        fail_parse('truncated MAPI scalar value') if size > remaining

        @pos += size
      end

      def skip_mv_scalars(base)
        elem = MV_SIZES.fetch(base) do
          fail_parse("unsupported MAPI MV type 0x#{base.to_s(16)}")
        end
        count = read_uint32('truncated MAPI value count')
        fail_parse('invalid MAPI value count') if count > MAX_MAPI_VALUES

        advance_padded(count * elem, 'truncated MAPI multi-value data')
      end

      def read_variable_values(base, prop_id)
        count = read_uint32('truncated MAPI value count')
        if count > MAX_MAPI_VALUES || (count * 4) > remaining ||
           (@value_count += count) > @max_values
          fail_parse('invalid MAPI value count')
        end

        keep = WANTED_IDS.include?(prop_id)
        count.times do |index|
          vlen = read_uint32('truncated MAPI value length')
          start = @pos
          advance_padded(vlen, 'truncated MAPI value data')
          record_value(prop_id, base, start, vlen) if keep && index.zero?
        end
      end

      def record_value(prop_id, base, start, vlen)
        if prop_id == PR_ATTACH_DATA
          record_data(base, @buf.byteslice(start, vlen))
        else
          if vlen > MAX_RAW_FILENAME_BYTES
            fail_parse('TNEF filename exceeds size limit')
          end

          text = decode_text(base, @buf.byteslice(start, vlen))
          @result[prop_id] = text unless text.empty?
        end
      end

      def record_data(base, raw)
        return unless base == PT_BINARY || base == PT_OBJECT

        # Keep PT_OBJECT bytes verbatim (including the 16-byte IID) to match
        # the legacy C tnef extractor's attachment bytes and digests.
        @result[PR_ATTACH_DATA] = raw
      end

      def decode_text(base, raw)
        case base
        when PT_UNICODE then Tnef.decode_unicode(raw)
        when PT_STRING8 then Tnef.decode_ansi(raw, @encoding)
        else ''
        end
      end

      def advance_padded(length, message)
        padded = (length + 3) & ~3
        fail_parse(message) if padded > remaining

        @pos += padded
      end

      def fail_parse(message)
        raise TNEFParsingError, message
      end
    end

    # Sequential bounds-checked parser for a TNEF TLV attribute stream.
    class Parser
      def initialize(content, max_files:, max_bytes:)
        @data = content.to_s.b
        @max_files = max_files
        @max_bytes = max_bytes
        @encoding = nil
        @attachments = []
        @current = nil
        @total_bytes = 0
        @mapi_props_left = MAX_TOTAL_MAPI_PROPS
        @mapi_values_left = MAX_TOTAL_MAPI_VALUES
      end

      def extract
        check_header
        parse_attributes
        build_output
      end

      private

      def check_header
        if @data.bytesize > @max_bytes
          fail_parse('TNEF input exceeds size limit')
        end
        fail_parse('not a TNEF stream') if @data.bytesize < HEADER_BYTES

        sig = @data.unpack1('V')
        fail_parse('not a TNEF stream') unless sig == SIGNATURE
      end

      def parse_attributes
        pos = HEADER_BYTES
        count = 0
        while @data.bytesize - pos >= ATTRIBUTE_HEADER_BYTES
          count += 1
          fail_parse('too many TNEF attributes') if count > MAX_ATTRIBUTES

          level, id_type, length = @data.unpack('CVV', offset: pos)
          val_start = pos + ATTRIBUTE_HEADER_BYTES
          if length + 2 > @data.bytesize - val_start
            fail_parse('truncated TNEF attribute')
          end

          handle_attribute(level, id_type & 0xFFFF, val_start, length)
          pos = val_start + length + 2
        end
      end

      def handle_attribute(level, attr_id, val_start, length)
        case level
        when LVL_MESSAGE
          handle_message_attribute(attr_id, val_start, length)
        when LVL_ATTACHMENT
          handle_attachment_attribute(attr_id, val_start, length)
        else
          fail_parse("invalid TNEF level #{level}")
        end
      end

      def handle_message_attribute(attr_id, val_start, length)
        return unless attr_id == ATT_OEM_CODEPAGE && length >= 4

        codepage = @data.unpack1('V', offset: val_start)
        @encoding = CODEPAGES.fetch(codepage, @encoding)
      end

      def handle_attachment_attribute(attr_id, val_start, length)
        return start_attachment if attr_id == ATT_ATTACH_RENDDATA

        fail_parse('attachment attribute before start marker') unless @current

        case attr_id
        when ATT_ATTACH_DATA
          store_data(:att_data, @data.byteslice(val_start, length))
        when ATT_ATTACH_TITLE
          store_ansi_name(:title, val_start, length)
        when ATT_ATTACH_TRANSPORT_FILENAME
          store_ansi_name(:transport_filename, val_start, length)
        when ATT_ATTACHMENT
          apply_mapi_properties(@data.byteslice(val_start, length))
        end
      end

      def store_ansi_name(key, val_start, length)
        if length > MAX_RAW_FILENAME_BYTES
          fail_parse('TNEF filename exceeds size limit')
        end

        assign_name_prop(
          key,
          Tnef.decode_ansi(@data.byteslice(val_start, length), @encoding)
        )
      end

      def start_attachment
        if @attachments.size >= @max_files
          fail_parse("more than #{@max_files} TNEF attachments")
        end

        @current = {}
        @attachments << @current
      end

      # Keeps both attAttachData and MAPI PR_ATTACH_DATA until build_output;
      # MAPI data takes precedence per MS-OXTNEF §2.1.3.
      def store_data(slot, bytes)
        previous = selected_data(@current)&.bytesize.to_i
        @current[slot] = bytes
        current = selected_data(@current)&.bytesize.to_i
        if @total_bytes - previous + current > @max_bytes
          fail_parse("TNEF outputs exceed #{@max_bytes} bytes")
        end

        @total_bytes = @total_bytes - previous + current
      end

      def selected_data(entry)
        entry[:mapi_data] || entry[:att_data]
      end

      def apply_mapi_properties(buf)
        reader = MapiProperties.new(buf, encoding: @encoding,
                                         max_props: @mapi_props_left,
                                         max_values: @mapi_values_left)
        props = reader.parse
        @mapi_props_left -= reader.property_count
        @mapi_values_left -= reader.value_count
        assign_name_prop(:long_filename,
                         props[MapiProperties::PR_ATTACH_LONG_FILENAME])
        assign_name_prop(:short_filename,
                         props[MapiProperties::PR_ATTACH_FILENAME])
        assign_name_prop(:display_name,
                         props[MapiProperties::PR_DISPLAY_NAME])
        return unless props.key?(MapiProperties::PR_ATTACH_DATA)

        store_data(:mapi_data, props[MapiProperties::PR_ATTACH_DATA])
      end

      def assign_name_prop(key, value)
        @current[key] = value if value && !value.empty?
      end

      def build_output
        result = []
        @attachments.each do |entry|
          data = selected_data(entry)
          next unless data

          name = sanitize_filename(entry, result.size + 1)
          result << { content: data, filename: name }
        end
        raise Empty, 'tnef produced no attachments' if result.empty?

        result.each_with_index.
          sort_by { |item, index| [item[:filename], index] }.
          map(&:first)
      end

      def sanitize_filename(entry, fallback_index)
        candidates = [
          entry[:long_filename], entry[:title], entry[:short_filename],
          entry[:transport_filename], entry[:display_name]
        ]
        candidates.each do |raw|
          next if raw.nil? || raw.empty?

          cleaned = truncate_filename(
            basename(raw).gsub(UNSAFE_FILENAME_CHARS, '').strip
          )
          return cleaned unless cleaned.empty? || %w[. ..].include?(cleaned)
        end
        "attachment-#{fallback_index}"
      end

      def basename(path)
        last = path.bytesize
        while last.positive? && path_separator?(path.getbyte(last - 1))
          last -= 1
        end
        return '' if last.zero?

        pos = last - 1
        pos -= 1 while pos >= 0 && !path_separator?(path.getbyte(pos))
        path.byteslice(pos + 1, last - pos - 1)
      end

      def path_separator?(byte)
        byte == 47 || byte == 92
      end

      def truncate_filename(name)
        return name if name.bytesize <= MAX_FILENAME_BYTES

        ext = File.extname(name)
        ext = '' if ext.bytesize > 32 || ext == name
        limit = MAX_FILENAME_BYTES - ext.bytesize
        stem = name.byteslice(0, limit).scrub('')
        stem = stem.chop while stem.bytesize > limit
        "#{stem}#{ext}"
      end

      def fail_parse(message)
        raise TNEFParsingError, message
      end
    end
  end
end
