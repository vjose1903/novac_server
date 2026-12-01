module ApplicationCable
  class Connection < ActionCable::Connection::Base
    identified_by :current_user

    def connect
      user_id = Rails.application.message_verifier("dgii_service_status_socket").verified(
        request.params[:ticket],
        purpose: "dgii_service_status_socket"
      )
      self.current_user = User.find_by(id: user_id) if user_id
      reject_unauthorized_connection unless current_user
    rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError
      reject_unauthorized_connection
    end
  end
end
