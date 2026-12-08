require 'spec_helper'

RSpec.describe FoiAttachment, 'reading its original part' do
  include MailReadHelpers

  let(:info_request) { FactoryBot.create(:info_request) }
  let(:message) do
    receive_incoming_mail('incoming-request-two-same-name.eml',
                          to: info_request.incoming_email)
    info_request.incoming_messages.last.tap(&:parse_raw_email!)
  end
  let(:attachment) do
    message.foi_attachments.to_a.last.tap(&:mask)
  end

  describe '#mail_attributes' do
    it 'asks for its own part only' do
      attachment
      reads = watch_mail_reads

      expect(attachment.unmasked_body).to include('hello')
      expect(reads.map { |read| read[:options] }).
        to eq([{ part: attachment.hexdigest }])
    end

    it 'finds a part whose digest has changed by its stored file, in a ' \
       'second read, and takes the part’s digest' do
      digest = attachment.hexdigest
      attachment.update_column(:hexdigest, '0' * 32)
      reads = watch_mail_reads

      expect(attachment.unmasked_body).to include('hello')
      expect(reads.map { |read| read[:options].keys }).
        to eq([[:part], [:stored]])
      expect(attachment.reload.hexdigest).to eq(digest)
    end

    it 'is missing when neither read finds it' do
      attachment.update_column(:hexdigest, '0' * 32)
      attachment.file.blob.upload(StringIO.new('nothing like it'))

      expect { attachment.unmasked_body }.to raise_error(
        FoiAttachment::MissingError, /missing in raw email/
      )
    end

    it 'is missing when it has no stored file to be found by' do
      attachment.update_column(:hexdigest, '0' * 32)
      attachment.file.blob.service.delete(attachment.file.blob.key)

      expect { attachment.unmasked_body }.to raise_error(
        FoiAttachment::MissingError, /missing from storage/
      )
    end

    it 'lets a refused read through' do
      attachment
      refuse_mail_reads

      expect { attachment.unmasked_body }.
        to raise_error(MailHandler::ReadRefused)
    end

    it 'preserves both by-value and PT_OBJECT attachments across reparse ' \
       'and recovers IID-prefixed PT_OBJECTs' do
      iid_istream = [0x0000000C, 0, 0, 0xC0, 0, 0, 0, 0, 0, 0, 0x46].
                    pack('VvvC8')
      iid_istorage = [0x0000000B, 0, 0, 0xC0, 0, 0, 0, 0, 0, 0, 0x46].
                     pack('VvvC8')
      payload = '%PDF-1.4 istream body'.b
      object_bytes = iid_istream + payload
      msg_bytes = iid_istorage + File.binread(MailHandler::OUTLOOK_SELF_TEST)
      pad_obj = (4 - (object_bytes.bytesize % 4)) % 4
      pad_msg = (4 - (msg_bytes.bytesize % 4)) % 4
      obj_mapi = [2].pack('V') +
                 [0x001E, 0x3707, 1, 11].pack('vvVV') + "object.pdf\0\0".b +
                 [0x000D, 0x3701, 1, object_bytes.bytesize].pack('vvVV') +
                 object_bytes + ("\0".b * pad_obj)
      msg_mapi = [2].pack('V') +
                 [0x001E, 0x3707, 1, 14].pack('vvVV') +
                 "forwarded.msg\0\0\0".b +
                 [0x000D, 0x3701, 1, msg_bytes.bytesize].pack('vvVV') +
                 msg_bytes + ("\0".b * pad_msg)
      rend = [2, (0x0006 << 16) | 0x9002, 14].pack('CVV') + ("\0".b * 16)
      tnef = [MailHandler::Tnef::SIGNATURE, 1].pack('Vv') +
             rend +
             [2, (0x0001 << 16) | 0x8010, 11].pack('CVV') +
             "direct.pdf\0\0\0".b +
             [2, (0x0006 << 16) | 0x800F, payload.bytesize].pack('CVV') +
             payload + "\0\0".b +
             rend +
             [2, (0x0006 << 16) | 0x9005, obj_mapi.bytesize].pack('CVV') +
             obj_mapi + "\0\0".b +
             rend +
             [2, (0x0006 << 16) | 0x9005, msg_mapi.bytesize].pack('CVV') +
             msg_mapi + "\0\0".b
      encoded = [tnef].pack('m').gsub("\n", "\r\n")
      raw = ['From: body@example.com', 'To: req@example.com',
             'Subject: Legacy PT_OBJECT', 'MIME-Version: 1.0',
             'Content-Type: multipart/mixed; boundary="tnef-boundary"', '',
             '--tnef-boundary', 'Content-Type: text/plain', '', 'Intro',
             '--tnef-boundary',
             'Content-Type: application/ms-tnef; name="winmail.dat"',
             'Content-Transfer-Encoding: base64', '',
             "#{encoded}--tnef-boundary--", ''].join("\r\n")

      im = FactoryBot.create(:incoming_message, info_request: info_request)
      im.raw_email.update!(data: raw)
      im.extract_attachments!

      direct = im.foi_attachments.find_by!(filename: 'direct.pdf')
      object = im.foi_attachments.find_by!(filename: 'object.pdf')
      forwarded = im.foi_attachments.find_by!(filename: 'forwarded.msg')
      expect(object.hexdigest).to eq(Digest::MD5.hexdigest(object_bytes))
      expect(forwarded.hexdigest).to eq(Digest::MD5.hexdigest(msg_bytes))

      # Reparsing preserves both requester-only and public PT_OBJECT records.
      expect { im.reload.extract_attachments! }.not_to raise_error
      expect(im.foi_attachments.pluck(:id)).
        to include(direct.id, object.id, forwarded.id)

      object.update_column(:prominence, 'public')
      expect { im.reload.extract_attachments! }.not_to raise_error
      expect(object.unmasked_body).to eq(object_bytes)
      expect(forwarded.unmasked_body).to eq(msg_bytes)

      # Stored-file fallback recovers the exact IID-prefixed bytes.
      forwarded.update_column(:hexdigest, '0' * 32)
      expect(forwarded.unmasked_body).to eq(msg_bytes)
      expect(forwarded.reload.hexdigest).to eq(Digest::MD5.hexdigest(msg_bytes))
    end
  end

  describe '#mask' do
    it 'masks the stored file in place without reading RawEmail' do
      attachment.update_column(:masked_at, nil)
      reads = watch_mail_reads

      attachment.mask

      expect(reads).to be_empty
      expect(attachment.reload).to be_masked
    end
  end
end
