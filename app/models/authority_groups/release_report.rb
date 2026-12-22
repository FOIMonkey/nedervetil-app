# == Schema Information
#
# Table name: external_release_reports
#
#  id                     :bigint           not null, primary key
#  external_release_id    :bigint
#  disclosure_document_id :bigint
#  reason                 :string           not null
#  details                :text             not null
#  reporter_email         :string
#  reported_url           :text
#  reported_title         :string
#  status                 :string           default("open"), not null
#  resolved_by_id         :bigint
#  resolved_at            :datetime
#  resolution_note        :text
#  replies                :jsonb            default([]), not null
#  created_at             :datetime         not null
#  updated_at             :datetime         not null
#

module AuthorityGroups
  # A visitor or interested-person report or complaint about a published
  # document, an external disclosure-log release, or search listings, with
  # admin resolution and reply audit trail (Online Safety Act 2023).
  class ReleaseReport < ApplicationRecord
    self.table_name = 'external_release_reports'

    REASONS = %w[
      illegal personal_data broken_link removal_appeal other
    ].freeze
    DOCUMENT_REASONS = %w[illegal personal_data other].freeze
    RELEASE_REASONS = %w[illegal personal_data broken_link other].freeze
    REASON_LABELS = {
      'illegal' => N_('Illegal content or content harmful to children'),
      'personal_data' => N_('Personal details published by mistake'),
      'broken_link' => N_('Broken or wrong link'),
      'removal_appeal' => N_('Appeal a removal'),
      'other' => N_('Something else')
    }.freeze
    STATUSES = %w[open hidden restored dismissed].freeze
    STATUS_LABELS = {
      'open' => N_('Open'),
      'hidden' => N_('Removed / hidden'),
      'restored' => N_('Restored'),
      'dismissed' => N_('Dismissed')
    }.freeze
    DETAILS_MAX = 4_000
    NOTE_MAX = 2_000

    belongs_to :external_release,
               class_name: 'AuthorityGroups::ExternalRelease',
               optional: true,
               inverse_of: :reports
    belongs_to :disclosure_document,
               class_name: 'Disclosures::Document',
               optional: true
    belongs_to :resolved_by, class_name: 'User', optional: true

    singleton_class.undef_method :open # Avoid Kernel.open warning
    scope :open, -> { where(status: 'open') }
    scope :resolved, -> { where.not(status: 'open') }
    scope :urgent, -> { where(reason: 'illegal') }
    scope :prioritised, -> {
      order(Arel.sql("CASE WHEN reason = 'illegal' THEN 0 ELSE 1 END"),
            created_at: :asc, id: :asc)
    }
    scope :newest_first, -> { order(created_at: :desc, id: :desc) }

    before_validation :normalise

    validates :reason,
              inclusion: { in: REASONS,
                           message: N_('Choose a reason for your report') }
    validates :status, inclusion: { in: STATUSES }
    validates :details,
              presence: { message: N_('Tell us what the problem is') },
              length: { maximum: DETAILS_MAX,
                        too_long: N_('Keep your report to 4,000 characters ' \
                                     'or fewer') }
    validates :resolution_note, length: { maximum: NOTE_MAX }, allow_blank: true
    validate :reporter_email_format, if: :will_save_change_to_reporter_email?
    validate :reported_url_format
    validate :appeal_has_url

    def self.reasons_for(document: nil, release: nil)
      return DOCUMENT_REASONS if document
      return RELEASE_REASONS if release

      REASONS
    end

    def open?
      status == 'open'
    end

    def priority?
      reason == 'illegal'
    end

    def document_report?
      disclosure_document_id.present?
    end

    def reason_label
      _(REASON_LABELS.fetch(reason, reason))
    end

    def status_label
      _(STATUS_LABELS.fetch(status, status))
    end

    def display_title
      disclosure_document&.title ||
        external_release&.title ||
        reported_title.presence ||
        reported_url.presence ||
        _('General safety or search complaint')
    end

    # Matches an unlinked URL-based report (such as a removal appeal) back to
    # its ExternalRelease using the indexed url_key column.
    def matched_release
      return external_release if external_release
      return nil if document_report? || reported_url.blank?
      return @matched_release if defined?(@matched_release)

      normalised = ExternalRelease.normalise_url(reported_url)
      key = normalised && ExternalRelease.url_key(normalised)
      @matched_release = if key
                           ExternalRelease.includes(public_body: :translations).
                             find_by(url_key: key)
                         end
    end

    def resolve_hide!(by:, note: nil)
      clean_note = note.to_s.strip.presence
      reason_text = clean_note || reason_label
      transaction do
        if disclosure_document
          if disclosure_document.stage_in?(:listed, :unlisted)
            Disclosures::Publication.new(disclosure_document, user: by).
              withdraw!(reason: reason_text)
          end
        elsif (target = matched_release)
          target.hide!(reason: reason_text)
          self.external_release = target
        end
        update!(status: 'hidden',
                resolved_by: by,
                resolved_at: Time.current,
                resolution_note: clean_note)
      end
    end

    def resolve_restore!(by:, note: nil)
      clean_note = note.to_s.strip.presence
      target = matched_release
      transaction do
        target&.unhide!
        self.external_release = target if target
        update!(status: 'restored',
                resolved_by: by,
                resolved_at: Time.current,
                resolution_note: clean_note)
      end
    end

    # Closing an appeal never publishes directly; check whether an admin
    # restored the document via the document manager.
    def restored_since_appeal?(document)
      open? && reason == 'removal_appeal' &&
        document.published_at.present? && document.published_at > created_at &&
        document.listed?
    end

    def record_restoration!(document, by:, note: nil)
      document.with_lock do
        with_lock do
          next false unless restored_since_appeal?(document)

          update!(status: 'restored', disclosure_document: document,
                  resolved_by: by, resolved_at: Time.current,
                  resolution_note: note.to_s.strip.presence)
        end
      end
    end

    def resolve_dismiss!(by:, note: nil)
      update!(status: 'dismissed',
              resolved_by: by,
              resolved_at: Time.current,
              resolution_note: note.to_s.strip.presence)
    end

    def send_reply!(subject:, body:, by:)
      clean_body = body.to_s.strip
      entry = { 'sent_at' => Time.current.utc.iso8601,
                'by_id' => by.id,
                'by_name' => by.name,
                'subject' => subject,
                'body' => clean_body }
      with_lock do
        update!(replies: replies + [entry])
        ContactMailer.from_admin_message(
          reporter_email, reporter_email, subject, clean_body
        ).deliver_now
      end
    end

    def notify_admins
      ReleaseReportMailer.new_report(self).deliver_now
    end

    private

    def normalise
      self.reason = reason.to_s.strip
      self.details = details.to_s.strip.presence
      self.reporter_email = reporter_email.to_s.strip.presence
      self.resolution_note = resolution_note.to_s.strip.presence
      snapshot_target
      normalise_reported_url
    end

    def snapshot_target
      if disclosure_document
        self.reported_title = disclosure_document.title if reported_title.blank?
      elsif external_release
        self.reported_url = external_release.url if reported_url.blank?
        self.reported_title = external_release.title if reported_title.blank?
      end
    end

    def normalise_reported_url
      raw = reported_url.to_s.strip.presence
      self.reported_url = raw
      return unless raw

      normalised = ExternalRelease.normalise_url(raw)
      self.reported_url = normalised if normalised
    end

    def reporter_email_format
      return if reporter_email.blank?
      return if MailHeaderValidator.address?(reporter_email)

      errors.add(:reporter_email,
                 _("Your email doesn't look like a valid address"))
    end

    def reported_url_format
      return if reported_url.blank?
      return if ExternalRelease.normalise_url(reported_url)

      errors.add(:reported_url,
                 _('Use a public link starting with http:// or https:// ' \
                   'without a username or password'))
    end

    def appeal_has_url
      return unless reason == 'removal_appeal' &&
                    external_release_id.blank? &&
                    disclosure_document_id.blank? &&
                    reported_url.blank?

      errors.add(:reported_url,
                 _('Include the link to the document or disclosure log entry'))
    end
  end
end
