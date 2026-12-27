require "json"
require "json-schema"
require "./input"
require "./matrix"
require "./placeholders"

module Packager
  # Describes a named sequence of commands that can depend on other workflows.
  class Workflow
    include JSON::Serializable
    include JSON::Serializable::Strict
    include ManifestRules

    # Prefix of the environment variables set by Packager.
    RESERVED_PREFIX = "PACKAGER_"

    @[JSON::Field(description: "Text shown by packager run --list")]
    property description : String = ""
    @[JSON::Field(description: "Workflows that must succeed first, in this order")]
    property needs : Array(String) = [] of String
    @[JSON::Field(description: "Values to run the steps with, one job per combination; {matrix.KEY} inserts a value")]
    property matrix : Hash(String, Array(String)) = {} of String => Array(String)
    @[JSON::Field(ignore_serialize: inputs.empty?, description: "Values given with packager run --input NAME=VALUE; {input.NAME} inserts one")]
    property inputs : Hash(String, Input) = {} of String => Input

    @[JSON::Field(description: "Environment variables for every step")]
    property env : Hash(String, String) = {} of String => String
    @[JSON::Field(description: "Names of environment variables that must be set and are masked in output")]
    property secrets : Array(String) = [] of String
    @[JSON::Field(description: "Directories to keep between runs in a clean checkout")]
    property cache : Cache? = nil
    @[JSON::Field(description: "Commands to run in order")]
    property steps : Array(Step)

    def initialize(@steps : Array(Step))
    end

    # Returns the names of the workflows to run for *name*, dependencies first and each one once.
    #
    # Raises `Error` when a workflow is unknown or the dependencies form a cycle.
    def self.order(workflows : Hash(String, Workflow), name : String) : Array(String)
      order = [] of String
      visit(workflows, name, [] of String, order)
      order
    end

    private def self.visit(workflows : Hash(String, Workflow), name : String, path : Array(String), order : Array(String)) : Nil
      return if order.includes?(name)
      if start = path.index(name)
        raise Error.new("workflow needs form a cycle: #{(path[start..] + [name]).join(" -> ")}")
      end
      unless workflow = workflows[name]?
        raise Error.new("workflow #{path.last.inspect} needs unknown workflow #{name.inspect}") unless path.empty?
        raise Error.new("unknown workflow #{name.inspect}; use packager run --list to see the available workflows")
      end
      path.push(name)
      workflow.needs.each { |need| visit(workflows, need, path, order) }
      path.pop
      order << name
    end

    # Raises `Error` when the workflow called *name* breaks a manifest rule.
    def validate!(name : String) : Nil
      unless name.matches?(/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/)
        raise Error.new("workflow name must start with an alphanumeric character and contain only alphanumerics, '.', '_' or '-': #{name.inspect}")
      end
      label = "workflow #{name.inspect}"
      raise Error.new("#{label} must contain at least one step") if @steps.empty?
      validate_secrets!(label)
      Matrix.validate!(@matrix, label)
      Input.validate!(@inputs, label)
      # Rules apply to the final values, which a matrix value can change.
      samples = Input.samples(@inputs)
      Matrix.legs(@matrix).each do |leg|
        leg_label = "#{label}#{Matrix.suffix(leg)}"
        resolve(Placeholders.new(leg, samples), leg_label).validate_steps!(leg_label)
      end
    end

    # Returns a copy without a matrix whose placeholders are replaced by *values*.
    #
    # Raises `Error` starting with *label* when a placeholder names an unknown key.
    #
    # :nodoc:
    def resolve(values : Placeholders, label : String) : Workflow
      workflow = dup
      workflow.matrix = {} of String => Array(String)
      workflow.inputs = {} of String => Input
      workflow.env = @env.transform_values { |value| values.expand(value, label) }
      workflow.cache = @cache.try(&.resolve(values, "#{label} cache"))
      workflow.steps = @steps.map_with_index { |step, index| step.resolve(values, "#{label} step #{index + 1}") }
      workflow
    end

    # :nodoc:
    def validate_steps!(label : String) : Nil
      validate_environment!(@env, label)
      @cache.try { |cache| validate_cache!(cache, "#{label} cache") }
      @steps.each_with_index do |step, index|
        step_label = "#{label} step #{index + 1}"
        raise Error.new("#{step_label} must not have an empty command") if step.run.empty?
        validate_executable!(step.run, step_label)
        validate_environment!(step.env, step_label)
        if directory = step.directory
          validate_relative_path!(directory, "#{step_label} directory")
        end
        if step.timeout.try { |seconds| seconds < 1 }
          raise Error.new("#{step_label} timeout must be at least 1 second")
        end
      end
    end

    # Raises `Error` when steps cannot receive the environment variable *name* with *value*.
    #
    # The message starts with *label* and never contains *value*.
    def self.validate_variable!(name : String, value : String, label : String) : Nil
      if name.empty? || name.includes?('=') || name.includes?('\0')
        raise Error.new("#{label} has an invalid environment variable name: #{name.inspect}")
      end
      if name.starts_with?(RESERVED_PREFIX)
        raise Error.new("#{label} must not set #{name}; names starting with #{RESERVED_PREFIX} are reserved")
      end
      raise Error.new("#{label} environment variable #{name} must not contain null bytes") if value.includes?('\0')
    end

    private def validate_secrets!(label : String) : Nil
      @secrets.each do |name|
        Workflow.validate_variable!(name, "", "#{label} secrets")
        if @env.has_key?(name) || @steps.any?(&.env.has_key?(name))
          raise Error.new("#{label} must not set its secret #{name} in env")
        end
      end
      raise Error.new("#{label} secrets must be unique") unless @secrets.uniq.size == @secrets.size
    end

    private def validate_cache!(cache : Cache, label : String) : Nil
      raise Error.new("#{label} must name at least one directory") if cache.directories.empty?
      raise Error.new("#{label} must name at least one key file") if cache.key.empty?
      cache.directories.each { |path| validate_relative_path!(path, "#{label} directory") }
      cache.key.each { |path| validate_relative_path!(path, "#{label} key file") }
      raise Error.new("#{label} key files must be unique") unless cache.key.uniq.size == cache.key.size
      cache.directories.each_combination(2) do |(first, second)|
        if first == second || first.starts_with?("#{second}/") || second.starts_with?("#{first}/")
          raise Error.new("#{label} directories must not overlap: #{first.inspect} and #{second.inspect}")
        end
      end
    end

    private def validate_environment!(env : Hash(String, String), label : String) : Nil
      env.each { |name, value| Workflow.validate_variable!(name, value, label) }
    end

    # Selects when a step runs, judged by the earlier steps of its workflow.
    enum Condition
      Success
      Failure
      Always

      # Returns whether a step runs after its workflow has *failed* or not.
      def met?(failed : Bool) : Bool
        always? || failed == failure?
      end
    end

    # Names directories that runs in a clean checkout take over from earlier ones.
    class Cache
      include JSON::Serializable
      include JSON::Serializable::Strict

      @[JSON::Field(description: "Project-relative directories to keep")]
      property directories : Array(String)
      @[JSON::Field(description: "Project-relative files whose contents select the kept version")]
      property key : Array(String)

      def initialize(@directories : Array(String), @key : Array(String))
      end

      # Returns a copy whose placeholders are replaced by *values*.
      #
      # :nodoc:
      def resolve(values : Placeholders, label : String) : Cache
        Cache.new(
          @directories.map { |path| values.expand(path, label) },
          @key.map { |path| values.expand(path, label) }
        )
      end
    end

    # Describes one command of a workflow.
    class Step
      include JSON::Serializable
      include JSON::Serializable::Strict

      @[JSON::Field(description: "Executable and arguments, run without a shell")]
      property run : Array(String)
      @[JSON::Field(description: "Text shown in logs and errors")]
      property name : String = ""
      @[JSON::Field(description: "Environment variables that override those of the workflow")]
      property env : Hash(String, String) = {} of String => String
      @[JSON::Field(description: "Project-relative working directory")]
      property directory : String? = nil
      @[JSON::Field(description: "Seconds after which the step is stopped and fails")]
      property timeout : Int32? = nil
      @[JSON::Field(key: "when", description: "Run after success (default), after a failure, or always")]
      property condition : Condition = Condition::Success
      @[JSON::Field(key: "continue-on-error", description: "Report a failure of this step without failing the workflow")]
      property? continue_on_error : Bool = false

      def initialize(@run : Array(String))
      end

      # :nodoc:
      def packager? : Bool
        run.first? == "packager"
      end

      # Returns a copy whose placeholders are replaced by *values*.
      #
      # :nodoc:
      def resolve(values : Placeholders, label : String) : Step
        step = dup
        step.run = @run.map { |argument| values.expand(argument, label) }
        step.name = values.expand(@name, label)
        step.env = @env.transform_values { |value| values.expand(value, label) }
        step.directory = @directory.try { |path| values.expand(path, label) }
        step
      end
    end
  end
end
