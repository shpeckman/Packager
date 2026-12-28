require "json"
require "random/secure"
require "../error"
require "../system/systemd"
require "../system/user_directory"

module Packager
  # Keeps the secrets of one project in a file that only the user can read.
  #
  # Each project sees only its own secrets, so that a manifest cannot ask for
  # those of another one.
  class SecretStore
    private alias Projects = Hash(String, Hash(String, String))

    # The size in bytes that one environment variable can hold, with some room for its name.
    MAXIMUM_SIZE = 120 * 1024

    # Returns the path of the file, which may not exist.
    def self.path : String
      File.join(UserDirectory.config, "packager", "secrets.json")
    end

    # Returns the path that names the project in the file.
    getter project : String

    @values : Hash(String, String)? = nil

    # Opens the secrets of *project*, which may no longer exist.
    def initialize(project : String, path : String = SecretStore.path)
      @project = Systemd.resolve(project)
      raise Error.new("the project path is not valid UTF-8: #{@project.inspect}") unless @project.valid_encoding?
      # The file may be a link into a directory with other configuration files.
      @path = Systemd.resolve(path)
    end

    # Returns the names of the stored secrets in alphabetical order.
    #
    # Raises `Error` if the file is invalid or if others can read it.
    def names : Array(String)
      values.keys.sort!
    end

    # Returns the environment variable *name*, or the stored secret if that is unset or empty.
    def []?(name : String) : String?
      ENV[name]?.presence || values[name]?
    end

    # Returns the values of *names*.
    #
    # Raises `Error` with the names of all that have no value.
    def fetch(names : Array(String)) : Hash(String, String)
      found = {} of String => String
      missing = names.reject do |name|
        self[name]?.try { |value| found[name] = value }
      end
      raise missing(missing) unless missing.empty?
      found
    end

    # Returns the error for the secrets *names*, which have no value.
    def missing(names : Array(String)) : Error
      message = "secrets not set: #{names.join(", ")}; "
      if workflow = ENV["PACKAGER_WORKFLOW"]?.presence
        # A step may run in a temporary checkout, whose path has no secrets.
        Error.new("#{message}add them to the secrets of the workflow #{workflow}")
      else
        Error.new("#{message}set the variable, or store it with packager secret set NAME #{Process.quote_posix(@project)}")
      end
    end

    # Stores *value* as the secret *name* and replaces an earlier one.
    def set(name : String, value : String) : Nil
      Workflow.validate_variable!(name, value, "secret")
      raise Error.new("the value of #{name} is empty") if value.blank?
      raise Error.new("the value of #{name} is not valid UTF-8") unless value.valid_encoding?
      raise Error.new("the value of #{name} is larger than #{MAXIMUM_SIZE // 1024} KiB") if value.bytesize > MAXIMUM_SIZE
      update { |stored| stored[name] = value }
    end

    # Removes the secret *name*.
    #
    # Raises `Error` if there is none.
    def unset(name : String) : Nil
      update do |stored|
        raise Error.new("there is no stored secret #{name} for #{@project}") unless stored.delete(name)
      end
    end

    private def values : Hash(String, String)
      @values ||= read[@project]? || {} of String => String
    end

    private def read : Projects
      return Projects.new unless info = File.info?(@path)
      unless info.permissions.value & 0o077 == 0
        raise Error.new("others can access the secrets in #{@path}; run chmod 600 #{Process.quote_posix(@path)}")
      end
      Projects.from_json(File.read(@path))
    rescue JSON::ParseException
      # The message of the exception could quote a secret.
      raise Error.new("invalid secrets file #{@path}")
    end

    private def update(& : Hash(String, String) ->) : Nil
      Dir.mkdir_p(File.dirname(@path))
      # Two commands at the same time must not lose each other's change.
      File.open("#{@path}.lock", "w", 0o600) do |lock|
        lock.flock_exclusive do
          projects = read
          stored = projects[@project]? || {} of String => String
          yield stored
          stored.empty? ? projects.delete(@project) : (projects[@project] = stored)
          write(projects)
          @values = stored
        end
      end
    end

    private def write(projects : Projects) : Nil
      temporary = "#{@path}.tmp-#{Random::Secure.hex(8)}"
      begin
        # The mode counts from the start, before anything is in the file.
        File.open(temporary, "w", 0o600) { |file| projects.to_pretty_json(file) }
        File.rename(temporary, @path)
      ensure
        File.delete?(temporary)
      end
    end
  end
end
