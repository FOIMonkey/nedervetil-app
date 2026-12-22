# ID-based email link targets so signed-out redirects never expose private
# request slugs or fragments before authentication and authorisation.
class InboxLinksController < ApplicationController
  before_action :set_no_crawl_headers

  def show
    response.headers['Cache-Control'] = 'private, no-store'
    return ask_to_login unless authenticated?

    case params[:kind]
    when 'replies'
      redirect_to incoming_message_path(readable(IncomingMessage))
    when 'requests'
      redirect_to request_path(readable(InfoRequest))
    when 'followups'
      redirect_to respond_to_last_path(readable(InfoRequest))
    when 'batches'
      redirect_to info_request_batch_path(readable(InfoRequestBatch))
    else
      raise ActiveRecord::RecordNotFound
    end
  end

  private

  def readable(model)
    record = model.find(params[:id])
    raise ActiveRecord::RecordNotFound if cannot?(:read, record)

    record
  end
end
