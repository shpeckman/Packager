module Packager
  # :nodoc:
  module ManifestRules
    private def validate_executable!(command : Array(String), label : String) : Nil
      raise Error.new("#{label} executable must not be empty") if command.first.empty?
      if command.any?(&.includes?('\0'))
        raise Error.new("#{label} arguments must not contain null bytes")
      end
    end

    private def validate_relative_path!(path : String, label : String) : Nil
      raise Error.new("#{label} must not be empty") if path.empty?
      raise Error.new("#{label} must be relative: #{path.inspect}") if path.starts_with?('/')
      if path.split('/').includes?("..") || path == "."
        raise Error.new("#{label} must not contain '.' or '..' path components: #{path.inspect}")
      end
      if path.split('/').any?(&.empty?) || path.split('/').includes?(".")
        raise Error.new("#{label} must be a clean relative path: #{path.inspect}")
      end
      if path.includes?('\n') || path.includes?('\r') || path.includes?('\0')
        raise Error.new("#{label} must not contain control characters")
      end
    end
  end
end
