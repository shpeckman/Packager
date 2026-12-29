# Workflows that a push of matching refs starts.
class Packager::PushRule
  include JSON::Serializable
  include JSON::Serializable::Strict
  include ManifestRules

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

  @[JSON::Field(ignore_serialize: paths.empty?, description: "Run only when a changed file matches, such as packages/core/**; relative to the top of the repository. Without it, every push of the refs counts")]
  property paths : Array(String) = [] of String

  # Returns whether a push of *ref* that changes *paths* starts the workflows.
  #
  # Paths are relative to the top of the repository. `nil` stands for unknown
  # changes, such as those of a new branch, and passes every path pattern.
  def match?(ref : String, paths : Enumerable(String)? = nil) : Bool
    return false unless @refs.any? { |pattern| File.match?(pattern, ref) }
    return true if @paths.empty? || paths.nil?
    paths.any? { |path| @paths.any? { |pattern| File.match?(pattern, path) } }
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
      check_pattern!(pattern, "#{label}: invalid ref pattern")
    end
    @paths.each do |pattern|
      validate_relative_path!(pattern, "#{label}: path pattern")
      check_pattern!(pattern, "#{label}: invalid path pattern")
    end
    @workflows.each do |name|
      raise Error.new("#{label} names the unknown workflow #{name.inspect}") unless known.includes?(name)
    end
  end

  private def check_pattern!(pattern : String, failure : String) : Nil
    File.match?(pattern, pattern)
  rescue File::BadPatternError
    raise Error.new("#{failure} #{pattern.inspect}")
  end
end
