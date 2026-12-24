require "../error"
require "./workflow"

module Packager
  # Reads the variables that a step wrote to its `PACKAGER_ENV` file.
  #
  # ```text
  # NAME=value
  # NAME<<END
  # several
  # lines
  # END
  # ```
  module ExportedEnvironment
    # Linux refuses to start programs with a longer `NAME=value`, in bytes.
    MAXIMUM_ENTRY_SIZE = 128 * 1024 - 1

    # Returns the variables in *content*, the last value winning.
    #
    # Raises `Error` for malformed lines, reserved names, and names in
    # *secrets*. Messages never contain values.
    def self.parse(content : String, secrets : Enumerable(String) = [] of String) : Hash(String, String)
      raise Error.new("PACKAGER_ENV must be valid UTF-8") unless content.valid_encoding?
      variables = {} of String => String
      lines = content.split('\n')
      index = 0
      while index < lines.size
        line = lines[index]
        index += 1
        next if line.empty?
        label = "PACKAGER_ENV line #{index}"
        assignment = line.index('=')
        heredoc = line.index("<<")
        if heredoc && (assignment.nil? || heredoc < assignment)
          name = line[0...heredoc]
          delimiter = line[(heredoc + 2)..]
          raise Error.new("#{label} has an empty delimiter") if delimiter.empty?
          stop = lines.index(delimiter, index) || raise Error.new("#{label} is missing its closing delimiter")
          value = lines[index...stop].join('\n')
          index = stop + 1
        elsif assignment
          name = line[0...assignment]
          value = line[(assignment + 1)..]
        else
          raise Error.new("#{label} must have the form NAME=value or NAME<<DELIMITER")
        end
        Workflow.validate_variable!(name, value, label)
        raise Error.new("#{label} must not replace the secret #{name}") if secrets.includes?(name)
        if name.bytesize + 1 + value.bytesize > MAXIMUM_ENTRY_SIZE
          raise Error.new("#{label} sets #{name} to more than 128 KiB")
        end
        variables[name] = value
      end
      variables
    end
  end
end
