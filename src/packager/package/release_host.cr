require "../error"

module Packager
  # Locates the release files of a repository on GitHub, GitLab or Tangled.
  struct ReleaseHost
    # What differs between the sites. *pattern* captures the repository path.
    # *releases* and *downloads* enclose the tag in the URL of a release file.
    # *latest* leads to the files of the newest release or, if *redirects*, to
    # the page of its tag.
    private record Site,
      url : String,
      pattern : String,
      releases : String,
      downloads : String,
      latest : String,
      redirects : Bool = false

    private SITES = [
      Site.new(
        url: "https://github.com",
        pattern: "(?:https://github\\.com/)?([A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+)",
        releases: "/releases/download",
        downloads: "",
        latest: "/releases/latest/download"),
      Site.new(
        url: "https://gitlab.com",
        pattern: "https://gitlab\\.com/([A-Za-z0-9_][A-Za-z0-9._-]*(?:/[A-Za-z0-9_][A-Za-z0-9._-]*)+)",
        releases: "/-/releases",
        downloads: "/downloads",
        latest: "/-/releases/permalink/latest/downloads"),
      Site.new(
        url: "https://tangled.org",
        pattern: "https://tangled\\.org/([A-Za-z0-9][A-Za-z0-9.:-]*/[A-Za-z0-9._-]+)",
        releases: "/tags",
        downloads: "/download",
        latest: "/tags/latest",
        redirects: true),
    ]

    # Regular expression, in JSON Schema syntax, for the repositories `.parse` accepts.
    PATTERN = "^(?:#{SITES.join('|', &.pattern)})$"

    # Returns the URL of the repository's page.
    getter url : String

    # Returns the host of *repository*, written as `OWNER/NAME` for GitHub or as
    # the URL of a repository on github.com, gitlab.com or tangled.org. Raises
    # `Error` for anything else.
    def self.parse(repository : String) : ReleaseHost
      SITES.each do |site|
        if match = repository.match(/\A#{site.pattern}\z/)
          return new(site, "#{site.url}/#{match[1].rchop(".git")}")
        end
      end
      raise Error.new("repository must be written as OWNER/NAME for GitHub, or as the URL of a repository on #{SITES.join(", ", &.url)}")
    end

    private def initialize(@site : Site, @url : String)
    end

    # Returns the URL that a release tag is appended to.
    def releases_url : String
      @url + @site.releases
    end

    # Returns the path between a release tag and the name of a file.
    def downloads_path : String
      @site.downloads
    end

    # Returns the shell word for the URL of *file* in the latest release.
    def latest(file : String) : String
      page = @url + @site.latest
      return "#{page}/#{file}" unless @site.redirects
      %("$(curl -fsSLo /dev/null -w '%{url_effective}' #{page})#{@site.downloads}/#{file}")
    end
  end
end
