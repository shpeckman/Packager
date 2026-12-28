module Packager
  # Holds the personal defaults from the user configuration file.
  #
  # A setting that the file leaves out is `nil`.
  struct Config
    include JSON::Serializable

    # Holds the defaults for workflow runs.
    struct Run
      include JSON::Serializable

      getter jobs : Int32?
      getter container : String?
      getter status : Bool?

      def initialize(@jobs = nil, @container = nil, @status = nil)
      end
    end

    # Holds the defaults for runners.
    struct Runner
      include JSON::Serializable

      @interval : String?

      def initialize(@interval = nil)
      end

      # Returns the time between two looks at the remote.
      def interval : Time::Span?
        return unless match = @interval.try(&.match(ConfigSchema::INTERVAL))
        amount = match[1].to_i
        case match[2]
        when "s" then amount.seconds
        when "m" then amount.minutes
        else          amount.hours
        end
      end
    end

    # Holds the defaults for new manifests.
    struct Init
      include JSON::Serializable

      getter formats : Array(String)?

      def initialize(@formats = nil)
      end
    end

    # Holds the settings of `packager package`.
    struct Package
      include JSON::Serializable

      getter command : Array(String)?

      def initialize(@command = nil)
      end
    end

    @run : Run?
    @runner : Runner?
    @init : Init?
    @package : Package?
    @pre_commit : Array(Array(String))?

    def initialize(@run = nil, @runner = nil, @init = nil, @package = nil, @pre_commit = nil)
    end

    def run : Run
      @run || Run.new
    end

    def runner : Runner
      @runner || Runner.new
    end

    def init : Init
      @init || Init.new
    end

    def package : Package
      @package || Package.new
    end

    # Returns the commands of the pre-commit hook in the order they run.
    def pre_commit : Array(Array(String))
      @pre_commit || [] of Array(String)
    end

    # Returns the path of the user configuration file, which may not exist.
    def self.path : String
      File.join(UserDirectory.config, "packager", "config.yml")
    end

    # Returns the configuration in *path*, or an empty one if there is no such file.
    #
    # Raises `Error` if the file is invalid.
    def self.load(path : String = self.path) : Config
      return new unless File.exists?(path)
      document = ManifestFile.read(path)
      ManifestFile.reject!(ConfigSchema.validate(document), "configuration", path)
      return new if document.raw.nil?
      config = from_json(document.to_json)
      minimum = Packager::Runner::MINIMUM_INTERVAL
      if (interval = config.runner.interval) && interval < minimum
        raise Error.new("invalid configuration #{path}: runner.interval must be at least #{minimum.total_seconds.to_i}s")
      end
      if config.pre_commit.any?(&.first.blank?)
        raise Error.new("invalid configuration #{path}: pre_commit has a command without a program")
      end
      if config.package.command.try(&.first.blank?)
        raise Error.new("invalid configuration #{path}: package.command has no program")
      end
      config
    rescue ex : JSON::ParseException | YAML::ParseException
      raise Error.new("invalid configuration #{path}: #{ex.message}")
    end
  end
end
