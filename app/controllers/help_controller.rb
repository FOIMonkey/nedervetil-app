# app/controllers/help_controller.rb:
# Show information about one particular request.
#
# Copyright (c) 2008 UK Citizens Online Democracy. All rights reserved.
# Email: hello@mysociety.org; WWW: http://www.mysociety.org/
class HelpController < ApplicationController
  include TurnstileCheck
  include FormDelivery

  # we don't even have a control subroutine for most help pages, just see their
  # templates

  before_action :long_cache
  before_action :catch_spam, only: [:contact]
  before_action :set_turnstile_required, only: [:contact]
  rate_limit to: 10, within: 1.hour, only: :contact,
             if: -> { request.post? }, name: 'help-contact'

  ContactSpamError = Class.new(StandardError)

  rescue_from ContactSpamError, ActionController::ParameterMissing do
    redirect_to frontpage_url
  end

  def unhappy
    @country_code = AlaveteliConfiguration.iso_country_code
    @info_request = nil
    if params[:url_title]
      @info_request = InfoRequest.find_by_url_title!(params[:url_title])
    end

    @refusal_advice = RefusalAdvice.default(@info_request)
    set_unhappy_regime
  end

  def contact
    keep_no_turbo_copy!
    clear_last_request_link if request.post? && params[:remove]
    find_linked_pages
    return unless request.post? && params[:submitted_contact_form]

    @contact = ContactValidator.new(contact_params)
    if !params[:remove] && contact_ready? && send_contact_message
      redirect_to frontpage_url, notice: _('Your message has been sent.')
    else
      render :contact, status: :unprocessable_content
    end
  end

  private

  def set_unhappy_regime
    @regime = if @info_request
                Deadlines.regime(@info_request)
              elsif Deadlines.review_days.key?(params[:law].to_s)
                params[:law].to_s
              end
    @where = if @regime
               Deadlines.scottish?(@regime) ? 'scotland' : 'uk'
             elsif HelpSite::Refusals::LAWS.key?(params[:where].to_s)
               params[:where].to_s
             end
  end

  def clear_last_request_link
    @last_request = nil
    session.delete(:last_request_id)
    cookies.delete(:last_request_id)
    cookies.delete(:last_body_id)
  end

  def find_linked_pages
    last_request_id = session[:last_request_id] || cookies[:last_request_id]
    last_request = InfoRequest.find_by(id: last_request_id.to_i)
    @last_request = last_request if can?(:read, last_request)
    @last_body = PublicBody.visible.find_by(id: cookies[:last_body_id].to_i)
  end

  def contact_ready?
    refusal = turnstile_refusal('contact') if @turnstile_required
    if refusal
      flash.now[:error] = refusal
      return false
    end

    @contact.valid?
  end

  def send_contact_message
    sent = deliver_form_mail(:contact) do
      ContactMailer.to_admin_message(
        @contact.name, @contact.email, @contact.subject, @contact.message,
        @user, @last_request, @last_body
      ).deliver_now
    end
    unless sent
      @contact.errors.add(:base, _("We couldn't confirm that your message " \
                                   "was sent. Please try again later."))
    end
    sent
  end

  def contact_params
    fields = params.expect(
      contact: [:name, :email, :subject, :message, :comment]
    )
    fields = fields.select { |_, value| value.is_a?(String) }
    if @user
      fields[:name] = @user[:name]
      fields[:email] = @user.email
    end
    fields.except(:comment)
  end

  def catch_spam
    return unless request.post? && params[:contact]
    return if params[:contact].is_a?(ActionController::Parameters) &&
              params[:contact][:comment].blank?

    raise ContactSpamError
  end

  # A signed-out visitor passes the person check (help/contact shows it).
  def set_turnstile_required
    @turnstile_required = !@user
  end
end
