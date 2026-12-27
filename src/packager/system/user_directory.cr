module Packager
  # Locates the base directories of the user, as the XDG specification defines them.
  module UserDirectory
    # Returns the directory for configuration files.
    def self.config : String
      resolve("XDG_CONFIG_HOME", ".config")
    end

    # Returns the directory for state files.
    def self.state : String
      resolve("XDG_STATE_HOME", ".local/state")
    end

    # The specification ignores relative paths.
    private def self.resolve(name : String, fallback : String) : String
      ENV[name]?.presence.try { |path| path if path.starts_with?('/') } || Path.home.join(fallback).to_s
    end
  end
end
