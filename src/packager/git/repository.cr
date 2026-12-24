require "json"
require "../system/command"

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
      return unless parts.size == 2 && host.matches?(/\A[a-z0-9][a-z0-9._-]*\z/)
      return unless parts.all? { |part| part.matches?(/\A[A-Za-z0-9._-]+\z/) && part != "." && part != ".." }
      new(host, parts[0], parts[1])
    end

    # Returns the repository on GitHub that a git remote *url* points to, or
    # `nil` when its host is not GitHub.
    #
    # Accepts host aliases of the SSH configuration, and GitHub Enterprise hosts
    # that `gh` is logged in to or that `GH_HOST` names.
    def self.resolve(url : String) : Repository?
      return unless repository = parse(url)
      host = repository.host
      host = ssh_host(host) unless url.matches?(%r{\A(?:https?|git)://}i)
      new(host, repository.owner, repository.name) if github?(host)
    end

    private def self.ssh_host(name : String) : String
      result = Command.run("ssh", ["-G", name], limit: 10.seconds)
      return name unless result.status.success?
      host = result.output.each_line.find(&.starts_with?("hostname ")).try(&.split(' ', 2)[1].strip.downcase) || name
      host == "ssh.github.com" ? "github.com" : host
    rescue Error
      # Without ssh the name can only be a real host.
      name
    end

    private def self.github?(host : String) : Bool
      return true if host == "github.com" || host.ends_with?(".ghe.com") || host == ENV["GH_HOST"]?.try(&.downcase)
      result = Command.run("gh", ["auth", "status", "--json", "hosts"], limit: 30.seconds)
      return false unless result.status.success?
      hosts = JSON.parse(result.output)["hosts"]?.try(&.as_h?)
      hosts ? hosts.has_key?(host) : false
    rescue Error | JSON::ParseException
      false
    end

    # Writes the repository as `owner/name`.
    def to_s(io : IO) : Nil
      io << owner << '/' << name
    end
  end
end
