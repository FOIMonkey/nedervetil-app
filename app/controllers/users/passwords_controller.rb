# Recovery changes the password and then requires complete sign-in.
class Users::PasswordsController < Devise::PasswordsController
  include AuthenticationPages
  include FormDelivery
  skip_before_action :require_no_authentication
  rate_limit to: 10, within: 15.minutes, only: [:create, :update],
             name: 'reset-ip'
  rate_limit to: 3, within: 15.minutes, only: :create, name: 'reset-email',
             by: -> { form_email(:password_change_user) }
  # Keyed on the token digest so the cache never stores a usable reset link.
  rate_limit to: 5, within: 15.minutes, only: :update, name: 'reset-token',
             by: -> { reset_digest(params[:reset_password_token].to_s) }
  rate_limit to: 10, within: 1.hour, only: :update, name: 'reset-account',
             by: -> { reset_account_key }

  def new
    render 'users/passwords/new'
  end

  def create
    address = form_email(:password_change_user)
    user = User.not_closed.find_user_by_email(address) if address.present?
    if user
      deliver_form_mail(:password_reset) do
        # Roll back token rotation if delivery fails so the previous link works.
        user.with_lock(requires_new: true) do
          next if user.closed? || !user.email.casecmp?(address)

          user.send_reset_password_instructions
        end
      end
    end
    render 'users/confirmations/check_email'
  end

  def edit
    token = params[:reset_password_token].to_s
    digest = reset_digest(token)
    account = User.find_by(reset_password_token: digest) if token.present?
    unless resettable?(account, digest)
      return render 'user/bad_token', status: :not_found
    end

    @reset_token = params[:reset_password_token]
    @totp_required = account.totp?
    render 'users/passwords/edit'
  end

  def update
    token = params[:reset_password_token].to_s
    digest = reset_digest(token)
    account = User.find_by(reset_password_token: digest) if token.present?
    data = reset_fields
    unless apply_reset(account, digest, data)
      unless resettable?(account, digest)
        return render 'user/bad_token', status: :unprocessable_content
      end

      @reset_token = token
      @password_change_user = account
      @totp_required = account.totp?
      return render 'users/passwords/edit', status: :unprocessable_content
    end
    sign_out_keeping_letter
    redirect_to signin_path, notice: changed_notice(account),
                             status: :see_other
  rescue ActionController::ParameterMissing
    head :unprocessable_content
  end

  private

  def apply_reset(account, digest, data)
    account&.with_lock do
      next false unless resettable?(account, digest)

      reset_under_savepoint(account, data)
    end
  end

  # Rolled back if the new password is invalid, so a typo does not use up a
  # recovery code or an authenticator code.
  def reset_under_savepoint(account, data)
    changed = false
    User.transaction(requires_new: true) do
      if second_factor_passed?(account, data[:otp_attempt])
        changed = reset_password_saved?(account, data)
        raise ActiveRecord::Rollback unless changed
      end
    end
    changed
  end

  def second_factor_passed?(account, code)
    return true unless account.totp?
    return true if account.verify_second_factor!(code)

    account.errors.add(:base, _('Invalid or expired authentication code.'))
    false
  end

  def reset_password_saved?(account, data)
    return false unless account.reset_password(
      data[:password], data[:password_confirmation]
    )

    confirm_on_reset!(account)
    true
  end

  # Resetting proves mailbox ownership; skip_confirmation! avoids Devise's
  # confirmation-window expiry check.
  def confirm_on_reset!(account)
    return if account.confirmed?

    account.skip_confirmation!
    account.save!
  end

  def changed_notice(account)
    if account.totp?
      _('Password changed. Sign in with your new password and your next ' \
        'authenticator code or another recovery code.')
    else
      _('Password changed. Please sign in.')
    end
  end

  def reset_digest(token)
    Devise.token_generator.digest(User, :reset_password_token, token)
  end

  def reset_account_key
    token = params[:reset_password_token].to_s
    if token.present?
      id = User.where(reset_password_token: reset_digest(token)).pick(:id)
      return "user:#{id}" if id
    end
    "ip:#{request.remote_ip}"
  end

  def resettable?(account, digest)
    account.present? && !account.closed? &&
      account.reset_password_token == digest &&
      account.reset_password_period_valid?
  end

  def reset_fields
    fields = params.require(:password_change_user)
    unless fields.is_a?(ActionController::Parameters)
      raise ActionController::ParameterMissing, :password_change_user
    end

    fields.permit(:password, :password_confirmation, :otp_attempt)
  end

  def sign_out_keeping_letter
    letter = session.to_hash.slice('pending_request_draft',
      'pending_draft_transfer')
    clear_session_credentials
    letter.each { |key, value| session[key] = value }
  end

  # Public reset URLs pass the token in :reset_password_token; override Devise's
  # default query-param check so valid links aren't redirected to sign-in.
  def assert_reset_token_passed
    head :not_found if params[:reset_password_token].blank?
  end
end
