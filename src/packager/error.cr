class Packager::Error < Exception
end

# Raised when a manifest or project directory does not exist.
class Packager::NotFound < Packager::Error
end
