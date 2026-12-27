module Packager
  class Error < Exception
  end

  # Raised when a manifest or project directory does not exist.
  class NotFound < Error
  end
end
