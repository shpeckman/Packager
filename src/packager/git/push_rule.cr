module Packager
  # Workflows that a push of matching refs starts.
  class PushRule
    include JSON::Serializable
    include JSON::Serializable::Strict

    # When the workflows run.
    enum Phase
      # Before git sends anything; a failure stops the push.
      Before
      # In the background, once the remote has the pushed ref.
      After
    end

    @[JSON::Field(description: "Full names of remote refs, such as refs/heads/main or refs/tags/v*; * does not match a slash, ** does")]
    property refs : Array(String)

    @[JSON::Field(description: "Workflows to run, in this order")]
    property workflows : Array(String)

    @[JSON::Field(description: "before (default) runs them ahead of the push and stops it on failure; after runs them in the background once the push has arrived")]
    property phase : Phase = Phase::Before

    # Returns whether one of the patterns matches *ref*.
    def match?(ref : String) : Bool
      @refs.any? { |pattern| File.match?(pattern, ref) }
    end

    # Raises `Error` for an invalid rule; *label* names it in messages and
    # *known* are the workflows of the manifest.
    def validate!(label : String, known : Enumerable(String)) : Nil
      raise Error.new("#{label} needs at least one ref pattern") if @refs.empty?
      raise Error.new("#{label} needs at least one workflow") if @workflows.empty?
      @refs.each do |pattern|
        unless pattern.starts_with?("refs/")
          raise Error.new("#{label}: ref pattern #{pattern.inspect} must start with refs/, as in refs/heads/main or refs/tags/v*")
        end
        begin
          File.match?(pattern, pattern)
        rescue File::BadPatternError
          raise Error.new("#{label}: invalid ref pattern #{pattern.inspect}")
        end
      end
      @workflows.each do |name|
        raise Error.new("#{label} names the unknown workflow #{name.inspect}") unless known.includes?(name)
      end
    end
  end
end
