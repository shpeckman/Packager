module Packager
  # A repository on GitHub or a GitHub Enterprise host.
  record Repository, host : String, owner : String, name : String do
    # Returns the repository that a git remote *url* points to, or `nil` when
    # the URL does not have the form of a GitHub remote.
    def self.parse(url : String) : Repository?
      match = url.match(%r{\A(?:https?|ssh|git)://(?:[^/]*@)?([^/:@]+)(?::\d+)?/(.+)\z}) ||
              url.match(%r{\A(?:[^/@:]+@)?([^/:@]+):(?!//)(.+)\z})
      return unless match
      host = match[1].downcase
      # GitHub serves SSH over the HTTPS port under a separate name.
      host = "github.com" if host == "ssh.github.com"
      parts = match[2].strip('/').rchop(".git").split('/')
      return unless parts.size == 2 && host.matches?(/\A[a-z0-9][a-z0-9.-]*\z/)
      return unless parts.all? { |part| part.matches?(/\A[A-Za-z0-9._-]+\z/) && part != "." && part != ".." }
      new(host, parts[0], parts[1])
    end

    # Writes the repository as `owner/name`.
    def to_s(io : IO) : Nil
      io << owner << '/' << name
    end
  end
end
