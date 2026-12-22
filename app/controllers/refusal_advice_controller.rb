##
# Controller to store advice, from the refusal advice wizard, given to users
# after their Info Requests are marked as refused/rejected.
#
class RefusalAdviceController < ApplicationController
  rate_limit to: 30, within: 10.minutes, only: :create, name: 'refusal-advice'
  before_action :authenticate

  def create
    # Guard against stale submissions referencing removed options.
    if action && valid_suggestions? &&
       (internal_redirect_to || help_page_redirect || external_redirect)
      log_event
    else
      show_advice_link
    end
  rescue ActionController::ParameterMissing
    show_advice_link
  end

  private

  def authenticate
    return unless info_request

    authenticated?(as: info_request.user) || ask_to_login(as: info_request.user)
  end

  def log_event
    return unless info_request && current_user

    info_request.log_event(
      'refusal_advice',
      **parsed_refusal_advice_params.merge(user_id: current_user.id)
    )
  end

  def internal_redirect_to
    return unless info_request

    case action.target[:internal]
    when 'followup'
      redirect_to new_request_followup_path(info_request.url_title)
    when 'internal_review'
      redirect_to new_request_followup_path(
        info_request.url_title, internal_review: '1'
      )
    when 'new_request'
      redirect_to new_request_to_body_path(
        url_name: info_request.public_body.url_name
      )
    end
  end

  def help_page_redirect
    help_page = action.target[:help_page]
    redirect_to help_general_path(template: help_page) if help_page
  end

  def external_redirect
    external = action.target[:external]
    redirect_to(external, allow_other_host: true) if external
  end

  def show_advice_link
    render :invalid_choice, status: :unprocessable_content
  end

  def action
    @action ||= begin
      id = refusal_advice_params.require(:id)
      RefusalAdvice.default(info_request).actions.find { |item| item.id == id }
    end
  end

  def valid_suggestions?
    groups = refusal_advice_params.fetch(:actions, {})
    groups.values.all?(ActionController::Parameters)
  end

  def info_request
    return unless url_title_param

    @info_request ||= InfoRequest.find_by!(url_title: url_title_param)
  end

  def url_title_param
    params[:url_title]
  end

  def refusal_advice_params
    @refusal_advice_params ||= params.expect(
      refusal_advice: [:id, { questions: {}, actions: {} }]
    )
  end

  def parsed_refusal_advice_params
    refusal_advice_params.merge(
      actions: refusal_advice_params.fetch(:actions, {}).
        each_pair do |_, suggestions|
          suggestions.transform_values! { |v| v == 'true' }
        end
    ).to_h
  end
end
