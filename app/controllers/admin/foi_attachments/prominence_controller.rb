# Allow admins to change the prominence of an FoiAttachment
class Admin::FoiAttachments::ProminenceController < AdminController
  ALLOWED_PROMINENCES = %w[requester_only hidden].freeze

  before_action :set_foi_attachment, :set_incoming_message, :set_info_request
  before_action :check_info_request

  def update
    unless ALLOWED_PROMINENCES.include?(prominence_params[:prominence])
      flash[:error] = 'Prominence is not included in the list'
      return redirect_to edit_admin_foi_attachment_path(@foi_attachment)
    end

    if @foi_attachment.update_and_log_event(
      **prominence_updates,
      event: { editor: admin_current_user }
    )

      @foi_attachment.expire

      flash[:notice] = 'Prominence updated.'
    else
      flash[:error] = @foi_attachment.errors.full_messages.to_sentence
    end

    redirect_to edit_admin_foi_attachment_path(@foi_attachment)
  end

  private

  def prominence_updates
    updates = prominence_params
    if updates[:prominence] == 'hidden'
      updates.merge(spreadsheet_reviewed_revision: nil)
    elsif release_reviewed_spreadsheet?(updates)
      revision = FoiAttachment::SpreadsheetHold.file_revision_key(
        @foi_attachment
      )
      updates.merge(spreadsheet_reviewed_revision: revision)
    else
      updates
    end
  end

  def release_reviewed_spreadsheet?(updates)
    return false unless updates[:prominence] == 'requester_only'
    return false unless FoiAttachment::SpreadsheetHold.held?(@foi_attachment)

    current = FoiAttachment::SpreadsheetHold.file_revision_key(@foi_attachment)
    current.present? && params[:reviewed_file_revision] == current
  end

  def prominence_params
    { prominence: foi_attachment_params[:prominence],
      prominence_reason: foi_attachment_params[:prominence_reason] }
  end

  def foi_attachment_params
    params.require(:foi_attachment).permit(:prominence, :prominence_reason)
  end

  def set_foi_attachment
    @foi_attachment = FoiAttachment.find(params[:foi_attachment_id])
  end

  def set_incoming_message
    @incoming_message = @foi_attachment&.incoming_message
  end

  def set_info_request
    @info_request = @incoming_message&.info_request
  end

  def check_info_request
    return if can? :admin, @info_request

    raise ActiveRecord::RecordNotFound
  end
end
