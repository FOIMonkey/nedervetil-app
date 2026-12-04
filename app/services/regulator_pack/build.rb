require 'tempfile'

# Publishes one private ZIP only while its builder still owns the partial
# file and can read the same inputs. The ZIP writer uses the open descriptor.
class RegulatorPack::Build
  Unauthorized = Class.new(StandardError)
  InputsChanged = Class.new(StandardError)
  private_constant :Unauthorized, :InputsChanged

  attr_reader :ability

  def initialize(request, user)
    @request = request
    @user = user
  end

  def publish(&write)
    # A lazy parse or mask can itself change the attachment snapshot. Start
    # the second attempt with a fresh marker and read all the bytes again.
    2.times do
      return ActiveRecord::Base.uncached do
        Current.without_memo { attempt(&write) }
      end
    rescue InputsChanged
      next
    end
    raise RegulatorPack::StaleBuildError, 'Inputs changed during both attempts'
  rescue Unauthorized
    nil
  end

  private

  attr_reader :request, :user

  def attempt
    authorize!
    id = SecureRandom.hex(16)
    target = RegulatorPack.path_for(id, info_request_id: request.id)
    with_partial(target) do |file|
      watermark = freshness
      check = -> do
        authorize!
        raise InputsChanged unless File.identical?(file, file.path)
        raise InputsChanged unless freshness == watermark
      end
      check.call
      yield file, check
      RegulatorPack.with_storage_lock do
        check.call
        File.rename(file.path, target)
      end
    end
    RegulatorPack.generate_token(pack_id: id, user_id: user.id,
                                 info_request_id: request.id,
                                 admin: user.active_admin?)
  end

  def with_partial(target)
    opened = false
    FileUtils.mkdir_p(target.dirname, mode: 0o700)
    File.chmod(0o700, target.dirname)
    name = [target.basename.to_s, '.partial']
    Tempfile.create(name, target.dirname) do |file|
      opened = true
      yield file.binmode
    end
  rescue Errno::ENOENT
    # The request directory can disappear before Tempfile obtains its fd.
    raise if opened

    authorize!
    raise InputsChanged
  end

  def authorize!
    @ability = Ability.new(user.reload)
    raise Unauthorized if user.closed? || !ability.can?(:read, request.reload)
  rescue ActiveRecord::RecordNotFound
    raise Unauthorized
  end

  def freshness
    rules = request.applicable_censor_rules.select(&:black?).sort_by(&:id)
    messages = request.incoming_messages.reorder(:id).pluck(:id, :prominence)
    attachments = request.foi_attachments.left_joins(:file_blob).
      reorder(:id).pluck(:id, :updated_at, :erased_at, :prominence,
                         'active_storage_attachments.blob_id',
                         'active_storage_blobs.checksum')
    [user.active_admin?, request.user_id, request.public_body_id,
     rules.map(&:attributes), messages, attachments]
  end
end
