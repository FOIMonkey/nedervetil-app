require 'spec_helper'

RSpec.describe MailHandler::Tnef do
  def tlv(level, id, type, payload, checksum: 0)
    id_type = (type << 16) | id
    [level, id_type, payload.bytesize].pack('CVV') +
      payload.b + [checksum].pack('v')
  end

  def tnef_stream(*records)
    [described_class::SIGNATURE, 1].pack('Vv') + records.join.b
  end

  def filenames_of(*records)
    described_class.extract(tnef_stream(*records)).map { |a| a[:filename] }
  end

  def renddata(level: 2)
    tlv(level, 0x9002, 0x0006, "\0" * 14)
  end

  def mapi_list(count, body = '')
    [count].pack('V') + body.b
  end

  def pad4(bytes)
    pad = (4 - (bytes.bytesize % 4)) % 4
    bytes.b + ("\0".b * pad)
  end

  def mapi_var_prop(type, id, *values)
    encoded = values.map { |val| [val.bytesize].pack('V') + pad4(val) }.join
    [type, id, values.size].pack('vvV') + encoded
  end

  def fixture_tnef(name)
    mail = Mail.read(file_fixture_name(name))
    part = mail.all_parts.find { |p| p.mime_type == 'application/ms-tnef' } ||
           mail
    part.body.decoded
  end

  describe '.extract on real fixtures' do
    it 'extracts the Word documents from incoming-request-tnef-attachments' do
      attachments = described_class.extract(
        fixture_tnef('incoming-request-tnef-attachments.eml')
      )

      expect(attachments.map { |a| [a[:filename], a[:content].bytesize] }).
        to eq([['FOI 09-02976i.doc', 82_944], ['FOI 09-02976iii.doc', 65_024]])
    end

    it 'raises Empty on a body-only TNEF with trailing CRLF padding' do
      expect do
        described_class.extract(fixture_tnef('incoming-request-tnef-only.eml'))
      end.to raise_error(described_class::Empty, /no attachments/)
    end

    it 'raises Empty on a body-only TNEF without attachments' do
      expect do
        described_class.extract(fixture_tnef('tnef-attachment-empty.eml'))
      end.to raise_error(described_class::Empty, /no attachments/)
    end

    it 'raises TNEFParsingError on a truncated TNEF' do
      expect do
        described_class.extract(fixture_tnef('tnef-attachment-truncated.eml'))
      end.to raise_error(MailHandler::TNEFParsingError, /truncated/)
    end
  end

  describe 'attachment extraction details' do
    it 'prefers Unicode PR_ATTACH_LONG_FILENAME over 8.3 attAttachTitle' do
      unicode_name = "résumé–2026.pdf\0".encode('UTF-16LE').b
      mapi = mapi_list(1, mapi_var_prop(0x001F, 0x3707, unicode_name))
      stream = tnef_stream(
        renddata,
        tlv(2, 0x8010, 0x0001, "RESUM~1.PDF\0"),
        tlv(2, 0x800F, 0x0006, '%PDF-1.7'),
        tlv(2, 0x9005, 0x0006, mapi)
      )

      attachments = described_class.extract(stream)
      expect(attachments).
        to eq([{ filename: 'résumé–2026.pdf', content: '%PDF-1.7'.b }])
    end

    it 'decodes attAttachTitle using attOemCodepage (including CP866)' do
      title = "caf\xE9.txt\0".b # Windows-1252 e-acute
      stream = tnef_stream(
        tlv(1, 0x9007, 0x0006, [1252, 0].pack('VV')),
        renddata,
        tlv(2, 0x8010, 0x0001, title),
        tlv(2, 0x800F, 0x0006, 'hello')
      )

      expect(described_class.extract(stream).first[:filename]).
        to eq('café.txt')

      cp866_title = "отчёт.txt\0".encode(Encoding::CP866).b
      cp866_stream = tnef_stream(
        tlv(1, 0x9007, 0x0006, [866, 0].pack('VV')),
        renddata,
        tlv(2, 0x8010, 0x0001, cp866_title),
        tlv(2, 0x800F, 0x0006, 'cyrillic')
      )

      expect(described_class.extract(cp866_stream).first[:filename]).
        to eq('отчёт.txt')
    end

    it 'falls back to attAttachTransportFilename (0x9001) when no other ' \
       'filename is present' do
      stream = tnef_stream(
        renddata,
        tlv(2, 0x9001, 0x0006, "C:\\tmp\\transport.pdf\0"),
        tlv(2, 0x800F, 0x0006, '%PDF-1.4')
      )

      expect(described_class.extract(stream)).
        to eq([{ filename: 'transport.pdf', content: '%PDF-1.4'.b }])
    end

    it 'strips Unix and Windows paths and unsafe characters from filenames' do
      stream = tnef_stream(
        renddata,
        tlv(2, 0x8010, 0x0001, "../../etc/passwd\0"),
        tlv(2, 0x800F, 0x0006, 'one'),
        renddata,
        tlv(2, 0x8010, 0x0001, "C:\\Users\\foi\\doc\r\n.txt\0"),
        tlv(2, 0x800F, 0x0006, 'two'),
        renddata,
        tlv(2, 0x8010, 0x0001, "..\0"),
        tlv(2, 0x800F, 0x0006, 'three')
      )

      names = described_class.extract(stream).map { |a| a[:filename] }
      expect(names).to eq(['attachment-3', 'doc.txt', 'passwd'])
    end

    it 'handles non-NUL-terminated MAPI strings' do
      mapi = mapi_list(1, mapi_var_prop(0x001E, 0x3707, 'no-nul.txt'))
      stream = tnef_stream(
        renddata,
        tlv(2, 0x800F, 0x0006, 'bytes'),
        tlv(2, 0x9005, 0x0006, mapi)
      )

      expect(described_class.extract(stream)).
        to eq([{ filename: 'no-nul.txt', content: 'bytes'.b }])
    end

    it 'handles colliding duplicate filenames without overflow' do
      records = Array.new(25) do |i|
        [renddata,
         tlv(2, 0x8010, 0x0001, "dup.txt\0"),
         tlv(2, 0x800F, 0x0006, "body-#{i}")]
      end.flatten

      attachments = described_class.extract(tnef_stream(*records))
      expect(attachments.size).to eq(25)
      expect(attachments.map { |a| a[:content] }).
        to eq(Array.new(25) { |i| "body-#{i}".b })
    end

    it 'extracts data from PR_ATTACH_DATA_BIN and PR_ATTACH_DATA_OBJ ' \
       '(including 16-byte empty objects)' do
      iid_istream = [0x0000000C, 0, 0, 0xC0, 0, 0, 0, 0, 0, 0, 0x46].
                    pack('VvvC8')
      bin_mapi = mapi_list(1, mapi_var_prop(0x0102, 0x3701, 'bin-payload'))
      obj_bytes = iid_istream + 'embedded'
      obj_mapi = mapi_list(1, mapi_var_prop(0x000D, 0x3701, obj_bytes))
      empty_obj_mapi = mapi_list(1, mapi_var_prop(0x000D, 0x3701, iid_istream))
      stream = tnef_stream(
        renddata,
        tlv(2, 0x8010, 0x0001, "a.bin\0"),
        tlv(2, 0x9005, 0x0006, bin_mapi),
        renddata,
        tlv(2, 0x8010, 0x0001, "b.msg\0"),
        tlv(2, 0x9005, 0x0006, obj_mapi),
        renddata,
        tlv(2, 0x8010, 0x0001, "c-empty.bin\0"),
        tlv(2, 0x9005, 0x0006, empty_obj_mapi)
      )

      expect(described_class.extract(stream)).to eq(
        [
          { filename: 'a.bin', content: 'bin-payload'.b },
          { filename: 'b.msg', content: obj_bytes },
          { filename: 'c-empty.bin', content: iid_istream }
        ]
      )
    end

    it 'prefers MAPI PR_ATTACH_DATA over attAttachData in either order' do
      mapi = mapi_list(1, mapi_var_prop(0x0102, 0x3701, '13-byte-file!'))
      stream = tnef_stream(
        renddata,
        tlv(2, 0x8010, 0x0001, "a-empty-att.txt\0"),
        tlv(2, 0x800F, 0x0006, ''),
        tlv(2, 0x9005, 0x0006, mapi),
        renddata,
        tlv(2, 0x8010, 0x0001, "b-nonempty-att.txt\0"),
        tlv(2, 0x800F, 0x0006, 'legacy'),
        tlv(2, 0x9005, 0x0006, mapi),
        renddata,
        tlv(2, 0x8010, 0x0001, "c-mapi-first.txt\0"),
        tlv(2, 0x9005, 0x0006, mapi),
        tlv(2, 0x800F, 0x0006, 'legacy')
      )

      expect(described_class.extract(stream)).to eq(
        [
          { filename: 'a-empty-att.txt', content: '13-byte-file!'.b },
          { filename: 'b-nonempty-att.txt', content: '13-byte-file!'.b },
          { filename: 'c-mapi-first.txt', content: '13-byte-file!'.b }
        ]
      )
    end

    it 'accounts for 4-byte per-element padding on multivalued 16-bit props' do
      # MS-OXTNEF §2.1.3.4: each PT_SHORT / PT_BOOLEAN element in an MV array
      # is padded to 4 bytes (2 elements = 8 bytes, not 4).
      mv_short = [0x1002, 0x0001, 2, 1, 0, 2, 0].pack('vvVvvvv')
      mv_bool = [0x100B, 0x0002, 2, 1, 0, 0, 0].pack('vvVvvvv')
      name = mapi_var_prop(0x001E, 0x3707, "after-mv.txt\0")
      data = mapi_var_prop(0x0102, 0x3701, 'mv-payload')
      mapi = mapi_list(4, mv_short + mv_bool + name + data)
      stream = tnef_stream(renddata, tlv(2, 0x9005, 0x0006, mapi))

      expect(described_class.extract(stream)).
        to eq([{ filename: 'after-mv.txt', content: 'mv-payload'.b }])
    end

    it 'falls through empty attAttachTitle and unsafe higher-precedence ' \
       'names to lower-precedence MAPI filenames' do
      short_mapi = mapi_list(1, mapi_var_prop(0x001E, 0x3704, "short.txt\0"))
      bad_long_mapi = mapi_list(
        2,
        mapi_var_prop(0x001E, 0x3707, "../..\0") +
        mapi_var_prop(0x001E, 0x3001, "fallback.pdf\0")
      )
      stream = tnef_stream(
        renddata,
        tlv(2, 0x8010, 0x0001, "\0"),
        tlv(2, 0x800F, 0x0006, 'one'),
        tlv(2, 0x9005, 0x0006, short_mapi),
        renddata,
        tlv(2, 0x800F, 0x0006, 'two'),
        tlv(2, 0x9005, 0x0006, bad_long_mapi)
      )

      expect(described_class.extract(stream)).to eq(
        [
          { filename: 'fallback.pdf', content: 'two'.b },
          { filename: 'short.txt', content: 'one'.b }
        ]
      )
    end

    it 'advances cleanly past valid named properties, scalars, and ' \
       'zero-count variable properties' do
      guid = "\x22".b * 16
      # MNID_ID named PT_LONG
      named_id = [0x0003, 0x8001].pack('vv') + guid + [0, 42, 7].pack('VVV')
      # MNID_STRING named PT_SHORT with 6-byte name (padded to 8)
      named_str = [0x0002, 0x8002].pack('vv') + guid +
                  [1, 6].pack('VV') + "a\0b\0\0\0\0\0".b + [1, 0].pack('vv')
      # Scalars: PT_SHORT, PT_BOOLEAN, PT_I8, PT_SYSTIME, PT_CLSID, MV_CLSID
      scalars = [0x0002, 0x0010, 1, 0].pack('vvvv') +
                [0x000B, 0x0011, 1, 0].pack('vvvv') +
                [0x0014, 0x0012].pack('vv') + ("\0".b * 8) +
                [0x0040, 0x0013].pack('vv') + ("\0".b * 8) +
                [0x0048, 0x0014].pack('vv') + guid +
                [0x1048, 0x0015, 2].pack('vvV') + (guid * 2)
      zero_var = [0x0102, 0x0016, 0].pack('vvV')
      name = mapi_var_prop(0x001E, 0x3707, "after-named.txt\0")
      data = mapi_var_prop(0x0102, 0x3701, 'ok-after-named')
      mapi = mapi_list(11, named_id + named_str + scalars + zero_var +
                           name + data)
      stream = tnef_stream(renddata, tlv(2, 0x9005, 0x0006, mapi))

      expect(described_class.extract(stream)).
        to eq([{ filename: 'after-named.txt', content: 'ok-after-named'.b }])
    end

    it 'accepts valid attachments followed by trailing CRLF padding' do
      stream = tnef_stream(
        renddata,
        tlv(2, 0x8010, 0x0001, "note.txt\0"),
        tlv(2, 0x800F, 0x0006, 'ok')
      ) + "\r\n".b

      expect(described_class.extract(stream)).
        to eq([{ filename: 'note.txt', content: 'ok'.b }])
    end

    it 'stops at a tail too short to hold an attribute header' do
      stream = tnef_stream(
        renddata,
        tlv(2, 0x8010, 0x0001, "note.txt\0"),
        tlv(2, 0x800F, 0x0006, 'ok')
      )
      expected = [{ filename: 'note.txt', content: 'ok'.b }]

      expect(described_class.extract(stream + 'abc'.b)).to eq(expected)
      expect(described_class.extract(stream + renddata.byteslice(0, 8))).
        to eq(expected)
      expect { described_class.extract(stream + ("\0".b * 12)) }.
        to raise_error(MailHandler::TNEFParsingError, /invalid TNEF level/)
    end

    it 'reads 8-bit names as UTF-8 only when no OEM codepage is declared' do
      codepage = tlv(1, 0x9007, 0x0006, [1252, 0].pack('VV'))
      utf8_title = [
        renddata,
        tlv(2, 0x8010, 0x0001, "café.txt\0".b),
        tlv(2, 0x800F, 0x0006, 'title')
      ]
      utf8_mapi = [
        renddata,
        tlv(2, 0x800F, 0x0006, 'mapi'),
        tlv(2, 0x9005, 0x0006,
            mapi_list(1, mapi_var_prop(0x001E, 0x3707, "café.pdf\0".b)))
      ]
      legacy_title = [
        renddata,
        tlv(2, 0x8010, 0x0001, "caf\xE9.txt\0".b),
        tlv(2, 0x800F, 0x0006, 'legacy')
      ]

      expect(filenames_of(*utf8_title)).to eq(['café.txt'])
      expect(filenames_of(*utf8_mapi)).to eq(['café.pdf'])
      expect(filenames_of(*legacy_title)).to eq(['café.txt'])
      expect(filenames_of(codepage, *utf8_title)).to eq(['cafÃ©.txt'])
    end

    it 'enforces max_files and max_bytes limits' do
      records = Array.new(3) do |i|
        [renddata,
         tlv(2, 0x8010, 0x0001, "f#{i}.txt\0"),
         tlv(2, 0x800F, 0x0006, '12345')]
      end.flatten
      stream = tnef_stream(*records)

      expect { described_class.extract(stream, max_files: 2) }.
        to raise_error(MailHandler::TNEFParsingError, /more than 2/)
      expect { described_class.extract(stream, max_bytes: 10) }.
        to raise_error(MailHandler::TNEFParsingError, /exceed 10 bytes|limit/)
    end

    it 'handles empty attAttachTitle and unsupported OEM codepages' do
      stream = tnef_stream(
        tlv(1, 0x9007, 0x0006, [1258, 0].pack('VV')),
        renddata,
        tlv(2, 0x8010, 0x0001, ''),
        tlv(2, 0x800F, 0x0006, 'empty-title'),
        renddata,
        tlv(2, 0x8010, 0x0001, "caf\xE9.txt\0".b),
        tlv(2, 0x800F, 0x0006, 'cp1258')
      )

      expect(described_class.extract(stream)).to eq(
        [
          { filename: 'attachment-1', content: 'empty-title'.b },
          { filename: 'café.txt', content: 'cp1258'.b }
        ]
      )
    end

    it 'preserves filename across multiple attAttachment MAPI blocks' do
      first_mapi = mapi_list(1, mapi_var_prop(0x001E, 0x3707, "real.pdf\0"))
      second_mapi = mapi_list(1, [0x0003, 0x3705, 1].pack('vvV'))
      stream = tnef_stream(
        renddata,
        tlv(2, 0x800F, 0x0006, 'pdf'),
        tlv(2, 0x9005, 0x0006, first_mapi),
        tlv(2, 0x9005, 0x0006, second_mapi)
      )

      expect(described_class.extract(stream)).
        to eq([{ filename: 'real.pdf', content: 'pdf'.b }])
    end

    it 'strips Unicode bidi overrides and caps oversized filenames at 255B' do
      bidi = "report\u202Egpj.exe\0".encode('UTF-16LE').b
      giant = ('é' * 200) + '.pdf'
      bidi_mapi = mapi_list(1, mapi_var_prop(0x001F, 0x3707, bidi))
      giant_mapi = mapi_list(
        1, mapi_var_prop(0x001F, 0x3707, "#{giant}\0".encode('UTF-16LE').b)
      )
      stream = tnef_stream(
        renddata,
        tlv(2, 0x800F, 0x0006, 'one'),
        tlv(2, 0x9005, 0x0006, bidi_mapi),
        renddata,
        tlv(2, 0x800F, 0x0006, 'two'),
        tlv(2, 0x9005, 0x0006, giant_mapi)
      )

      names = described_class.extract(stream).map { |a| a[:filename] }
      expect(names.first).to eq('reportgpj.exe')
      expect(names.last.bytesize).to be <= 255
      expect(names.last).to end_with('.pdf')
      expect(names.last).to be_valid_encoding
    end

    it 'rejects raw filenames exceeding MAX_RAW_FILENAME_BYTES before ' \
       'decoding and extracts deep path basenames without splitting' do
      oversized = ('/a' * 2500) + '.pdf'
      oversized_title = tnef_stream(
        renddata,
        tlv(2, 0x8010, 0x0001, "#{oversized}\0"),
        tlv(2, 0x800F, 0x0006, 'x')
      )
      oversized_mapi = tnef_stream(
        renddata,
        tlv(2, 0x800F, 0x0006, 'x'),
        tlv(2, 0x9005, 0x0006,
            mapi_list(1, mapi_var_prop(0x001F, 0x3707,
                                       "#{oversized}\0".encode('UTF-16LE').b)))
      )
      deep = ('/a' * 1000) + '/dir_é/leaf.pdf/'
      deep_stream = tnef_stream(
        renddata,
        tlv(2, 0x800F, 0x0006, 'ok'),
        tlv(2, 0x9005, 0x0006,
            mapi_list(1, mapi_var_prop(0x001F, 0x3707,
                                       "#{deep}\0".encode('UTF-16LE').b)))
      )

      expect { described_class.extract(oversized_title) }.
        to raise_error(MailHandler::TNEFParsingError, /filename exceeds/)
      expect { described_class.extract(oversized_mapi) }.
        to raise_error(MailHandler::TNEFParsingError, /filename exceeds/)
      expect(described_class.extract(deep_stream)).
        to eq([{ filename: 'leaf.pdf', content: 'ok'.b }])
    end

    it 'caps cumulative MAPI properties across attachments' do
      props = [0x0001, 0x0001].pack('vv') * 10_000
      mapi = mapi_list(10_000, props)
      records = Array.new(6) do
        [renddata, tlv(2, 0x800F, 0x0006, 'x'), tlv(2, 0x9005, 0x0006, mapi)]
      end.flatten

      expect { described_class.extract(tnef_stream(*records)) }.
        to raise_error(MailHandler::TNEFParsingError, /property count/)
    end

    it 'caps cumulative MAPI variable values across attachments' do
      prop = [0x0102, 0x0010, 10_000].pack('vvV') + ("\0".b * 40_000)
      mapi = mapi_list(1, prop)
      records = Array.new(11) do
        [renddata, tlv(2, 0x800F, 0x0006, 'x'), tlv(2, 0x9005, 0x0006, mapi)]
      end.flatten

      expect { described_class.extract(tnef_stream(*records)) }.
        to raise_error(MailHandler::TNEFParsingError, /value count/)
    end
  end

  describe 'defensive handling of malformed TNEF and MAPI inputs' do
    def expect_clean_tnef_error(stream)
      expect { described_class.extract(stream) }.
        to raise_error(MailHandler::TNEFParsingError)
    end

    it 'ignores attAttachModifyDate with wrong type or < 14 bytes' do
      wrong_type = tnef_stream(
        renddata,
        tlv(2, 0x8013, 0x0001, '12345'),
        tlv(2, 0x8010, 0x0001, "ok.txt\0"),
        tlv(2, 0x800F, 0x0006, 'ok')
      )
      short_date = tnef_stream(
        renddata,
        tlv(2, 0x8013, 0x0003, '123'),
        tlv(2, 0x8010, 0x0001, "ok.txt\0"),
        tlv(2, 0x800F, 0x0006, 'ok')
      )

      expect(described_class.extract(wrong_type).first[:filename]).
        to eq('ok.txt')
      expect(described_class.extract(short_date).first[:filename]).
        to eq('ok.txt')
    end

    it 'rejects invalid attribute level bytes' do
      expect_clean_tnef_error(tnef_stream(tlv(3, 0x9003, 0x0006, '12345678')))
    end

    it 'rejects attachment attributes before attAttachRenddata' do
      expect_clean_tnef_error(tnef_stream(tlv(2, 0x9005, 0x0006, '12345678')))
      expect_clean_tnef_error(tnef_stream(tlv(2, 0x800F, 0x0006, 'orphan')))
    end

    it 'rejects huge attribute lengths without allocating' do
      header = [described_class::SIGNATURE, 1, 1, 0x00069003, 0xFFFFFFF0].
               pack('VvCVV')
      expect_clean_tnef_error(header + ('A' * 16))
    end

    it 'rejects truncated GUID named properties' do
      mapi = mapi_list(1, [0x0102, 0x9009].pack('vv') + ("\x11".b * 4))
      expect_clean_tnef_error(
        tnef_stream(renddata, tlv(2, 0x9005, 0x0006, mapi))
      )
    end

    it 'rejects attAttachment MAPI buffers <= 4 bytes' do
      ['', "\x01\x00".b, "\x01\x00\x00\x00".b].each do |buf|
        expect_clean_tnef_error(
          tnef_stream(renddata, tlv(2, 0x9005, 0x0006, buf))
        )
      end
    end

    it 'rejects huge MAPI property counts' do
      [0xFFFFFFFF, 0x7FFFFFFF, 100_000].each do |count|
        mapi = mapi_list(count, "\0" * 8)
        expect_clean_tnef_error(
          tnef_stream(renddata, tlv(2, 0x9005, 0x0006, mapi))
        )
      end
    end

    it 'rejects invalid or out-of-bounds MAPI GUID named-property fields' do
      guid = "\x11".b * 16
      bad_kind = mapi_list(1, [0x0102, 0x9009].pack('vv') + guid +
                              [0xFFFFFFFF].pack('V'))
      zero_len = mapi_list(1, [0x0102, 0x9009].pack('vv') + guid +
                              [1, 0].pack('VV') + ("\0" * 4))
      oob_len = mapi_list(1, [0x0102, 0x9009].pack('vv') + guid +
                             [1, 65_536].pack('VV') + 'AAAA')

      [bad_kind, zero_len, oob_len].each do |mapi|
        expect_clean_tnef_error(
          tnef_stream(renddata, tlv(2, 0x9005, 0x0006, mapi))
        )
      end
    end

    it 'handles zero and huge MAPI value counts safely' do
      zero_vals = mapi_list(1, [0x0102, 0x1009, 0].pack('vvV'))
      huge_vals = mapi_list(1, [0x0102, 0x1009, 0xFFFFFFFF].pack('vvV'))

      expect_clean_tnef_error(
        tnef_stream(renddata, tlv(2, 0x9005, 0x0006, zero_vals))
      )
      expect_clean_tnef_error(
        tnef_stream(renddata, tlv(2, 0x9005, 0x0006, huge_vals))
      )
    end

    it 'rejects MAPI value lengths exceeding buffer' do
      oob_val = mapi_list(
        1, [0x0102, 0x1009, 1, 0x00FFFFFF].pack('vvVV') + ('B' * 16)
      )
      expect_clean_tnef_error(
        tnef_stream(renddata, tlv(2, 0x9005, 0x0006, oob_val))
      )
    end

    it 'handles zero-length PT_UNICODE MAPI values safely' do
      zero_uni = mapi_list(1, [0x001F, 0x3707, 1, 0].pack('vvVV'))
      stream = tnef_stream(
        renddata,
        tlv(2, 0x8010, 0x0001, "fallback.txt\0"),
        tlv(2, 0x800F, 0x0006, 'ok'),
        tlv(2, 0x9005, 0x0006, zero_uni)
      )

      expect(described_class.extract(stream)).
        to eq([{ filename: 'fallback.txt', content: 'ok'.b }])
    end

    it 'ignores message-level RTF and MAPI body properties' do
      bad_rtf_uncompressed = [
        0x00000010, 0x10000000, 0x414C454D, 0
      ].pack('VVVV')
      bad_rtf_short = "\0" * 16
      mapi1 = mapi_list(1, mapi_var_prop(0x0102, 0x1009, bad_rtf_uncompressed))
      mapi2 = mapi_list(1, mapi_var_prop(0x0102, 0x1009, bad_rtf_short))
      stream = tnef_stream(
        tlv(1, 0x9003, 0x0006, mapi1),
        tlv(1, 0x9003, 0x0006, mapi2)
      )

      expect { described_class.extract(stream) }.
        to raise_error(described_class::Empty)
    end
  end
end
