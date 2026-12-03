module ApplicationCable
  class Connection < ActionCable::Connection::Base
    identified_by :current_user, :socket_purpose

    def connect
      ticket = request.params[:ticket]
      scopes = {
        "dgii_service_status_socket" => "dgii_service_status_socket",
        "dgii_send_jobs_socket" => "dgii_send_jobs_socket"
      }
      scopes.each do |purpose, verifier_name|
        begin
          user_id = Rails.application.message_verifier(verifier_name).verified(ticket, purpose: purpose)
          if user_id
            self.current_user = User.find_by(id: user_id)
            self.socket_purpose = purpose if current_user
          end
          current_user.present?
        rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError
          false
        end
        break if current_user
      end
      reject_unauthorized_connection unless current_user
    end
  end
end
