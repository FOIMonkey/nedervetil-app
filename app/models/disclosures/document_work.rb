module Disclosures
  # A private receipt for document work. The queue only carries its ID.
  class DocumentWork < ApplicationRecord
    self.table_name = 'disclosure_document_work'

    IDLE_LIMIT = 2.hours
    RUNNING_LIMIT = 10.minutes
    RETENTION = 2.days
    ACTIVE = %w[queued running].freeze
    CHANGED = N_('A document changed. Check it again and retry.').freeze

    belongs_to :document
    belongs_to :user
    encrypts :payload, :outcome

    # seen: signed source keys from the review page (falls back to current
    # state at enqueue).
    def self.enqueue!(kind, documents, user:, input: {}, seen: nil)
      sources = documents.to_h do |doc|
        [doc.id, seen ? seen.fetch(doc.id) : SourceRevision.key(doc)]
      end
      payload = JSON.generate(input)
      name_inputs = [Checks.names_of(user), user.email] if kind == 'name_check'
      key = Digest::SHA256.hexdigest(
        JSON.generate([kind, user.id, sources.sort, payload, name_inputs])
      )
      now = Time.current
      expired(now).where(dedupe_key: key).update_all(
        status: 'failed', dedupe_key: nil, attempt_token: nil, payload: nil,
        updated_at: now
      )
      work = find_by(dedupe_key: key)
      work ||= create_or_find_by!(dedupe_key: key) do |row|
        row.assign_attributes(document: documents.first, user: user, kind: kind,
                              sources: sources, payload: payload)
      end
      work.enqueue if work.previously_new_record?
      work
    end

    def self.expired(now)
      where(status: 'running', updated_at: ...(now - RUNNING_LIMIT)).
        or(where(status: %w[queued failed], updated_at: ...(now - IDLE_LIMIT)))
    end
    private_class_method :expired

    def self.prune(now: Time.current)
      where(updated_at: ...(now - RETENTION)).delete_all
    end

    def enqueue
      job_class = kind == 'name_check' ? RenderJob : PublishJob
      job = job_class.perform_later(id)
      fail!(_('Couldn’t queue this work. Please try again.')) unless job
    rescue StandardError => e
      Rails.logger.warn("Document work #{id} could not be queued (#{e.class})")
      fail!(_('Couldn’t queue this work. Please try again.'))
    end

    def active?
      limit = status == 'running' ? RUNNING_LIMIT : IDLE_LIMIT
      status.in?(ACTIVE) && updated_at >= limit.ago
    end

    def succeeded?
      status == 'succeeded'
    end

    def start!
      now = Time.current
      queued = self.class.where(status: 'queued',
                                updated_at: (now - IDLE_LIMIT)..)
      stale = self.class.where(status: 'running',
                               updated_at: ...(now - RUNNING_LIMIT))
      @attempt_token = SecureRandom.uuid
      queued.or(stale).where(id: id).update_all(
        status: 'running', attempt_token: @attempt_token, outcome: nil,
        updated_at: now
      ) == 1
    end

    def retry!
      claimed.update_all(status: 'queued', attempt_token: nil, outcome: nil,
                         updated_at: Time.current)
    end

    def heartbeat!
      claimed.update_all(updated_at: Time.current)
    end

    def progress!(completed)
      claimed.update_all(outcome: JSON.generate(completed: completed),
                         updated_at: Time.current)
    end

    # Also keeps expiry from replacing this attempt during the file update.
    def lock_attempt!
      raise_expired! unless claimed.lock.pick(:id)
    end

    def documents!
      found = Document.where(id: sources.keys).
        includes(foi_attachment: :file_blob).index_by { _1.id.to_s }
      sources.map do |id, source|
        document = found[id]
        unless document && SourceRevision.key(document) == source
          raise Error::Refused, _(CHANGED)
        end

        document
      end
    end

    def input
      JSON.parse(payload || '{}', symbolize_names: true)
    end

    def result
      JSON.parse(outcome || '{}')
    end

    def finish!(**result)
      key = dedupe_key if kind == 'name_check'
      completed = claimed.update_all(
        status: 'succeeded', attempt_token: nil, payload: nil,
        outcome: JSON.generate(result),
        dedupe_key: key, updated_at: Time.current
      )
      raise_expired! unless completed == 1
    end

    def fail!(message)
      key = dedupe_key if kind == 'name_check'
      work = if @attempt_token
               claimed
             else
               self.class.where(id: id, status: 'queued')
             end
      work.update_all(
        status: 'failed', attempt_token: nil, payload: nil,
        outcome: JSON.generate(error: message.to_s.truncate(1000)),
        dedupe_key: key, updated_at: Time.current
      )
    end

    private

    def claimed
      self.class.where(id: id, status: 'running',
                       attempt_token: @attempt_token)
    end

    def raise_expired!
      message = _('This work has expired. Please try again.')
      raise Error::Refused, message
    end
  end
end
