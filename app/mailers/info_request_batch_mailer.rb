# Copyright (c) 2013 UK Citizens Online Democracy. All rights reserved.
# Email: hello@mysociety.org; WWW: http://www.mysociety.org/

# Notifies the requester once an InfoRequestBatch finishes sending, reporting
# sent, failed, interrupted, and uncontactable authorities.
class InfoRequestBatchMailer < ApplicationMailer
  # outcomes: InfoRequestBatch::Outcomes summarising per-authority status.
  def batch_sent(info_request_batch, outcomes, user)
    @info_request_batch = info_request_batch
    @outcomes = outcomes
    @unrequestable = outcomes.skipped
    @url = inbox_link_url('batches', @info_request_batch.id)

    mail_user(user, subject: -> {
      if outcomes.complete?
        _('We sent your batch request')
      else
        _('Check your batch request')
      end
    })
  end
end
