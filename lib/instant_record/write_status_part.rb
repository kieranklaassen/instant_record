module InstantRecord
  # What the write_status partial draws from, in one object under the partial's
  # own name: the phone's compiler takes every other local of a partial for a
  # string.
  class WriteStatusPart
    attr_reader :standing, :amendable, :base_path, :return_to

    # `amend` names the columns a person may change; those written are offered.
    def initialize(standing, amend, settled, base_path, return_to)
      @standing = standing
      @amendable = standing.actions.include?("amend") ? amend.map { |name| name.to_s }.select { |name| standing.wrote.key?(name) } : []
      @settled = settled
      @base_path = base_path
      @return_to = return_to
    end

    def shown?
      @standing.held? || @standing.waiting? || @standing.returned? || (@settled && @standing.settled?)
    end

    def since
      WriteStatus.stamp(@standing.at).to_s
    end

    def until_release
      WriteStatus.stamp(@standing.release_at).to_s
    end
  end
end
