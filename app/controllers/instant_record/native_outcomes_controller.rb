module InstantRecord
  # How an over-the-air release went on a phone, for an app that wants to know
  # (ReleaseOutcomes in native/ios):
  #
  #   config.instant_record.native_outcomes = ->(outcome) { ReleaseOutcome.create!(outcome) }
  #
  # An outcome has `install`, a random id the phone's copy of the app made,
  # `channel`, `number`, `outcome` and `why`. Anyone can send one, so it says
  # what may be so and decides nothing. No session, cookie or token is read. An
  # app limits how many it takes as it does for its other open addresses.
  class NativeOutcomesController < ActionController::API
    MOST = 1024
    OUTCOMES = %w[opened refused left].freeze

    def create
      taker = Rails.application.config.instant_record.native_outcomes
      return head :not_found unless taker
      return head :unsupported_media_type unless request.content_mime_type&.json?
      return head 413 if request.content_length.to_i > MOST

      outcome = read
      return head :bad_request unless outcome

      taker.call(outcome)
      head :no_content
    end

    private

    # Only what is asked for, and of the shape it has.
    def read
      text = request.body.read(MOST + 1).to_s
      given = JSON.parse(text) if text.bytesize <= MOST
      return unless given.is_a?(Hash)

      install, channel, number, outcome, why = given.values_at("install", "channel", "number", "outcome", "why")
      return unless install.is_a?(String) && install.match?(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/)
      return unless channel.nil? || (channel.is_a?(String) && channel.match?(/\A[a-z0-9][a-z0-9-]{0,31}\z/))
      return unless number.is_a?(Integer) && number.between?(1, 99_999_999_999_999)
      return unless OUTCOMES.include?(outcome) && (why.nil? || (why.is_a?(String) && why.match?(/\A[A-Za-z]{0,32}\z/)))

      { install: install, channel: channel, number: number, outcome: outcome, why: why.presence }
    rescue JSON::ParserError, EncodingError
      nil
    end
  end
end
