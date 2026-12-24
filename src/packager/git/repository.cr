require "json"
require "../system/command"

module Packager
  # A repository on GitHub, a GitHub Enterprise host or gitlab.com.
  #
  # On GitLab the owner may be a nested group such as `group/subgroup`.
  record Repository, host : String, owner : String, name : String do
    # Names under which the hosts serve SSH over the HTTPS port.
    SSH_ALIASES = {
      "ssh.github.com"    => "github.com",
      "altssh.gitlab.com" => "gitlab.com",
    }

    # Returns the repository that a git remote *url* points to, or `nil` when
    # the URL does not name an owner and a repository on a host.
    def self.parse(url : String) : Repository?
      match = url.match(%r{\A(?:https?|ssh|git)://(?:[^/]*@)?([^/:@]+)(?::\d+)?/(.+)\z}) ||
              url.match(%r{\A(?:[^/@:]+@)?([^/:@]+):(?!//)(.+)\z})
      return unless match
      host = canonical(match[1].downcase)
      parts = match[2].strip('/').rchop(".git").split('/')
      return unless parts.size >= 2 && host.matches?(/\A[a-z0-9][a-z0-9._-]*\z/)
      return unless parts.all? { |part| part.matches?(/\A[A-Za-z0-9._-]+\z/) && part != "." && part != ".." }
      name = parts.pop
      new(host, parts.join('/'), name)
    end

    # Returns the repository on GitHub or GitLab that a git remote *url* points
    # to, or `nil` when its host is neither.
    #
    # Accepts host aliases of the SSH configuration, and GitHub Enterprise hosts
    # that `gh` is logged in to or that `GH_HOST` names.
    def self.resolve(url : String) : Repository?
      return unless repository = parse(url)
      host = repository.host
      host = ssh_host(host) unless url.matches?(%r{\A(?:https?|git)://}i)
      resolved = new(host, repository.owner, repository.name)
      return resolved if resolved.gitlab?
      # Only GitLab has nested groups.
      resolved if !repository.owner.includes?('/') && github?(host)
    end

    # Returns whether the repository is on gitlab.com.
    def gitlab? : Bool
      host == "gitlab.com"
    end

    private def self.canonical(host : String) : String
      SSH_ALIASES.fetch(host, host)
    end

    private def self.ssh_host(name : String) : String
      result = Command.run("ssh", ["-G", name], limit: 10.seconds)
      return name unless result.status.success?
      host = result.output.each_line.find(&.starts_with?("hostname ")).try(&.split(' ', 2)[1].strip.downcase) || name
      canonical(host)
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
