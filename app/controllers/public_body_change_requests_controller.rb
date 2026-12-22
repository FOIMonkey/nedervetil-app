# Renders and processes the form for visitors or signed-in users to suggest a
# new authority or an updated request email, with honeypot and Turnstile checks.
class PublicBodyChangeRequestsController < ApplicationController
  include TurnstileCheck
  include FormDelivery

  before_action :keep_no_turbo_copy!
  before_action :catch_spam, only: [:create]
  before_action :set_turnstile_required
  read_only only: :create
  rate_limit to: 10, within: 1.hour, only: :create, name: 'change-request'

  def new
    @change_request = PublicBodyChangeRequest.new

    if params[:body]
      @change_request.public_body =
        PublicBody.find_by_url_name_with_historic(params[:body])
      check_public_body
    end

    set_title
  end

  def create
    @change_request =
      PublicBodyChangeRequest.from_params(change_request_params, @user)
    check_public_body
    set_title

    refusal = turnstile_refusal('change_request') if @turnstile_required
    if refusal
      @change_request.errors.add(:base, refusal)
      render action: 'new', status: :unprocessable_content
    elsif @change_request.save
      deliver_form_mail(:change_request, record_id: @change_request.id) do
        @change_request.send_message
      end
      redirect_to frontpage_url, notice: @change_request.thanks_notice
    else
      render action: 'new', status: :unprocessable_content
    end
  end

  private

  def set_title
    @title = if @change_request.public_body
               _('Ask us to update the email address for {{public_body_name}}',
                 public_body_name: @change_request.public_body.name)
             else
               _('Ask us to add an authority')
             end
  end

  def check_public_body
    body = @change_request.public_body
    raise ActiveRecord::RecordNotFound if body && !body.publicly_listed?
  end

  def catch_spam
    fields = params[:public_body_change_request]
    return unless fields.is_a?(ActionController::Parameters)

    redirect_to frontpage_url if fields[:comment].present?
  end

  def change_request_params
    @change_request_params ||= params.expect(
      public_body_change_request: [:user_name, :user_email, :public_body_id,
                                   :public_body_name, :public_body_email,
                                   :source_url, :notes]
    )
  end

  def set_turnstile_required
    @turnstile_required = !@user
  end
end
