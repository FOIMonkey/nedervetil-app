# Re-applies black and public censor rules after an InfoRequest moves to a
# different user or public body. Non-public masks and caches are cleared
# atomically inside move_to_user / move_to_public_body.
class InfoRequest::MoveRemaskJob < ApplicationJob
  queue_as :low

  def perform(info_request_id, old_had_black_rules: false,
              new_scope_type: nil, new_scope_id: nil)
    info_request = InfoRequest.find_by(id: info_request_id) or return
    return unless scope_matches?(info_request, new_scope_type, new_scope_id)

    remask_private_attachments(info_request, old_had_black_rules)
    remask_public_attachments(info_request, new_scope_type, new_scope_id)
  end

  private

  def scope_matches?(info_request, scope_type, scope_id)
    case scope_type
    when 'User' then info_request.user_id == scope_id
    when 'PublicBody' then info_request.public_body_id == scope_id
    else false
    end
  end

  def remask_private_attachments(info_request, old_had_black_rules)
    info_request.foi_attachments.not_erased.
      where.not(prominence: 'public').find_each do |attachment|
        next unless attachment.file.attached?

        remask_private_attachment(attachment, old_had_black_rules)
      end
  end

  def remask_private_attachment(attachment, old_had_black_rules)
    if old_had_black_rules && attachment.black_masked? &&
       !attachment.manual_black_mask? && !attachment.applied_revisions.exists?
      return if attachment.remask_from_email!
    end
    return if attachment.masked?

    FoiAttachment::MaskJob.unlock!(attachment)
    FoiAttachment::MaskJob.perform_now(attachment)
  end

  def remask_public_attachments(info_request, scope_type, scope_id)
    rules = CensorRule.where(censorable_type: scope_type,
                             censorable_id: scope_id).
            order(created_at: :desc).to_a
    return if rules.empty?

    info_request.foi_attachments.not_erased.
      where(prominence: 'public').find_each do |attachment|
        next unless attachment.file.attached?

        rules.each do |rule|
          attachment.reload
          Disclosures::RuleRemask.apply_to_attachment!(attachment, rule)
        end
      end
  end
end
