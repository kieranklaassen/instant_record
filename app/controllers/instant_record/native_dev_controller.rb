require "instant_record/native/dev"

module InstantRecord
  # Tells a debug build of the app where the development engine's key is
  # (bin/rails instant_record:dev, DevelopmentEngine in native/ios).
  #
  # It answers while an engine runs, in a local environment, to a request of
  # this machine's, in JSON, with no CORS headers, and to no web page
  # (Native::Dev::Doors). What it gives is a file's path and not the key: the
  # file can be read by the developer alone, and so by a simulator's apps,
  # which run as the developer.
  class NativeDevController < ActionController::API
    before_action :local_development_only
    before_action { head :unsupported_media_type unless request.content_mime_type&.json? }

    def show
      return head(:not_found) unless Native::Dev.running(Rails.root)

      response.headers["Cache-Control"] = "no-store"
      render json: { path: Native::Dev.key_file(Rails.root) }
    end

    private

    def local_development_only
      head :not_found unless Rails.env.local? && request.local? && Native::Dev::Doors.refusal(Native::Dev::Doors.headers(request.env)).nil?
    end
  end
end
