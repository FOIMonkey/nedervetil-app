class InfoRequestBatchMailerPreview < ActionMailer::Preview
  def batch_sent
    InfoRequestBatchMailer.batch_sent(info_request_batch, outcomes, user)
  end

  private

  def info_request_batch
    InfoRequestBatch.new(
      id: 1,
      title: 'My batch request'
    )
  end

  def outcomes
    InfoRequestBatch::Outcomes.new(
      sent: InfoRequest.limit(2).to_a, failed: [], unresolved: [],
      waiting: [], skipped: [PublicBody.first]
    )
  end

  def user
    User.first
  end
end
