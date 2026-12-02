module Disclosures
  # Disclosure errors with user-facing messages. Stale: changed since page load.
  # NotReady: source file is mid-masking. NeedsAdmin: requires admin review.
  class Error < StandardError
    Refused = Class.new(self)
    NotReady = Class.new(Refused)

    # Raised when a requester's publish must go to admin review.
    class NeedsAdmin < Refused
      attr_reader :findings

      def initialize(message = nil, findings: [])
        @findings = Array(findings)
        super(message)
      end
    end

    Stale = Class.new(self)
  end
end
