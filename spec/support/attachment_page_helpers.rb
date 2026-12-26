# Selects requester or /admin attachment URLs based on the signed-in user.
module AttachmentPageHelpers
  def sign_in(user)
    @admin_pages = user.is_admin?
    super
  end

  def drafts_path(record)
    return admin_manage_attachment_revisions_path(record) if @admin_pages

    manage_attachment_revisions_path(record)
  end

  def apply_draft_path(record, draft)
    if @admin_pages
      return apply_admin_manage_attachment_revision_path(record, draft)
    end

    apply_manage_attachment_revision_path(record, draft)
  end
end
