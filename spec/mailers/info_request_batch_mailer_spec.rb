require 'spec_helper'

RSpec.describe InfoRequestBatchMailer do
  def outcomes(**groups)
    InfoRequestBatch::Outcomes.new(
      **{ sent: [], failed: [], unresolved: [], waiting: [], skipped: [] }.
        merge(groups)
    )
  end

  describe 'when sending batch sent notification' do
    before do
      @user = FactoryBot.create(:user)
      @info_request_batch = FactoryBot.create(
        :info_request_batch, title: 'Example title'
      )
      @public_body = FactoryBot.create(:public_body)
      @sent = FactoryBot.create(:info_request)
      @mail = InfoRequestBatchMailer.batch_sent(
        @info_request_batch, outcomes(sent: [@sent]), @user
      )
    end

    it 'renders the subject' do
      expect(@mail.subject).
        to eq('We sent your batch request')
    end

    it 'shows the title in the message but leaves it out of delivery logs' do
      batch = FactoryBot.create(:info_request_batch, title: "Apostrophe's")
      mail = InfoRequestBatchMailer.batch_sent(batch, outcomes, @user)
      expect(mail.subject).to eq('We sent your batch request')
      expect(mail.body.decoded).to include("Apostrophe's")
    end

    context "when the user does not use default locale" do
      before do
        @user.locale = 'es'
        @mail = InfoRequestBatchMailer.batch_sent(
          @info_request_batch, outcomes(sent: [@sent]), @user
        )
      end

      it "translates the subject" do
        expect(@mail.subject).
          to eq "Hemos enviado tu solicitud en lote"
      end
    end

    it 'renders the receiver email' do
      expect(@mail.to).to eq([@user.email])
    end

    it 'renders the sender email' do
      expect(@mail.from).to eq([blackhole_email])
    end

    it 'assigns @url' do
      mail_url = @mail.body.to_s[/(http:\/\/.*)/, 1]
      expect(mail_url).to eq(inbox_link_url('batches', @info_request_batch.id))
    end

    it 'distinguishes queued requests from a failed attempt' do
      waiting = FactoryBot.create(:info_request)
      mail = InfoRequestBatchMailer.batch_sent(
        @info_request_batch, outcomes(waiting: [waiting]), @user
      )
      expect(mail.subject).to eq('Check your batch request')
      expect(mail.body.decoded).
        to include("We haven’t sent it to #{waiting.public_body.name} yet.")
    end

    it 'distinguishes failures, uncertain delivery and skipped authorities' do
      failed = FactoryBot.create(:info_request)
      unresolved = FactoryBot.create(:info_request)
      mail = InfoRequestBatchMailer.batch_sent(
        @info_request_batch,
        outcomes(sent: [@sent], failed: [failed], unresolved: [unresolved],
                 skipped: [@public_body]),
        @user
      )
      body = mail.body.to_s.squish
      expect(mail.subject).to eq('Check your batch request')
      expect(body).to include('We sent it to one authority.')
      expect(body).to include(
        "We couldn’t send it to #{failed.public_body.name}."
      )
      expect(body).to include(
        "Sending to #{unresolved.public_body.name} was interrupted"
      )
      expect(body).to include('haven’t sent it again in case it arrived')
      expect(body).to include(
        "We couldn’t include #{@public_body.name} in this batch."
      )
    end
  end
end
