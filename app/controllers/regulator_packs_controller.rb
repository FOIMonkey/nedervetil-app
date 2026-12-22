# Serves temporary regulator-pack ZIP archives to authenticated, authorised
# readers via a signed download token.
class RegulatorPacksController < ApplicationController
  include AuthenticationPages

  def show
    return require_sign_in_for_pack unless authenticated?

    payload = RegulatorPack.verify_token(params[:token])
    unless payload && payload[:user_id] == @user.id
      return render :gone, status: :gone
    end

    @info_request = InfoRequest.find_by(id: payload[:info_request_id])
    unless @info_request && can?(:read, @info_request) &&
           (!payload[:admin] || @user.active_admin?)
      raise ActiveRecord::RecordNotFound
    end

    path = RegulatorPack.ready_path(payload[:pack_id],
                                    info_request_id: payload[:info_request_id])
    return render :gone, status: :gone unless path

    send_file(path,
              filename: "#{@info_request.url_title}.zip",
              type: 'application/zip')
  end

  private

  def require_sign_in_for_pack
    # Never put the signed download token into the sign-in return path.
    flash[:notice] = _('Sign in, then open the download link in your email ' \
                       'again.')
    ask_to_login
  end
end
