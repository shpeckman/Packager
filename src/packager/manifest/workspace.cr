# Lists the packages of a monorepo, which the `workspace` key of its top manifest names.
class Packager::Workspace
  # Describes a package of a workspace.
  struct Member
    # Returns the directory, relative to the top of the repository.
    getter path : String

    # Returns the manifest in that directory.
    getter manifest : Manifest

    # :nodoc:
    def initialize(@path, @manifest)
    end

    # Returns the name in the manifest.
    def name : String
      manifest.name
    end

    # Returns the names of the members that this one needs.
    def needs : Array(String)
      manifest.needs
    end
  end

  # Returns the members, each one after those it needs.
  getter members : Array(Member)

  @by_path : Hash(String, Member)

  # Returns the workspace of the manifest in *root*, the top of the repository.
  #
  # Raises `Error` when there is no manifest with a `workspace` key, a pattern
  # matches no member, or the names or needs of the members are invalid.
  def self.open(root : String) : Workspace
    path = ManifestFile.find(root)
    raise Error.new("there is no manifest in #{root}") unless File.file?(path)
    open(root, ManifestFile.load(path))
  end

  # :ditto:
  def self.open(root : String, manifest : Manifest) : Workspace
    settings = manifest.workspace || raise Error.new("the manifest in #{root} has no workspace")
    new(root, find(root, settings.members))
  end

  # :nodoc:
  def initialize(@root : String, members : Array(Member))
    @members = Workspace.order(members)
    @by_path = @members.to_h { |member| {member.path, member} }
  end

  # Returns the member that the file or directory *path* belongs to, or `nil`
  # when it is in none.
  #
  # *path* is relative to the top of the repository. When members contain each
  # other, the innermost one counts.
  def member_at(path : String) : Member?
    path = path.rchop('/')
    until path.empty?
      if member = @by_path[path]?
        return member
      end
      path = path.rpartition('/')[0]
    end
  end

  # Returns the members that changed since *revision*, and those that need them,
  # in the order of `#members`.
  #
  # Compares the work tree, with its untracked files, with the point where the
  # histories of *revision* and `HEAD` parted. A change outside of all members
  # affects every member, and so do unrelated histories. Raises `Error` when
  # *revision* is not a commit.
  def affected(revision : String) : Array(Member)
    from = Git.commit?(@root, revision) || raise Error.new("#{revision.inspect} is not a commit")
    head = Git.commit?(@root, "HEAD") || raise Error.new("the repository has no commits")
    base = Git.run?(@root, "merge-base", from, head) || return members.dup
    changed = Git.run(@root, "diff", "--name-only", "-z", "--no-renames", "--no-relative", "--no-ext-diff", base, "--")
    untracked = Git.run(@root, "ls-files", "--others", "--exclude-standard", "-z")
    affected_by((changed + untracked).split('\0', remove_empty: true))
  end

  # Returns the members that a change of *paths* affects, as `#affected` does.
  #
  # The paths are relative to the top of the repository.
  def affected_by(paths : Enumerable(String)) : Array(Member)
    names = Set(String).new
    paths.each do |path|
      member = member_at(path)
      return members.dup unless member
      names << member.name
    end
    # The members that one needs come before it, so one pass finds them all.
    members.select do |member|
      names << member.name if member.needs.any? { |need| names.includes?(need) }
      names.includes?(member.name)
    end
  end

  private def self.find(root : String, patterns : Array(String)) : Array(Member)
    paths = patterns.flat_map do |pattern|
      found = Glob.entries(root, pattern).select do |directory|
        File.info?(directory, follow_symlinks: false).try(&.directory?) && File.file?(ManifestFile.find(directory))
      end
      raise Error.new("no directory with a manifest matches the workspace member #{pattern.inspect}") if found.empty?
      found.map { |directory| Path[directory].relative_to(root).to_s }
    end
    paths.uniq!.sort!.map { |path| Member.new(path, ManifestFile.load(ManifestFile.find(File.join(root, path)))) }
  end

  # :nodoc:
  #
  # Raises `Error` when names are not unique, or needs are unknown or form a cycle.
  def self.order(members : Array(Member)) : Array(Member)
    by_name = {} of String => Member
    members.each do |member|
      if other = by_name[member.name]?
        raise Error.new("the workspace members #{other.path} and #{member.path} are both called #{member.name.inspect}")
      end
      by_name[member.name] = member
    end
    ordered = {} of String => Member
    members.each { |member| visit(by_name, member, [] of String, ordered) }
    ordered.values
  end

  private def self.visit(by_name : Hash(String, Member), member : Member, path : Array(String), ordered : Hash(String, Member)) : Nil
    name = member.name
    return if ordered.has_key?(name)
    if start = path.index(name)
      raise Error.new("workspace needs form a cycle: #{(path[start..] + [name]).join(" -> ")}")
    end
    path.push(name)
    member.needs.each do |need|
      needed = by_name[need]? || raise Error.new("workspace member #{name.inspect} needs unknown member #{need.inspect}")
      visit(by_name, needed, path, ordered)
    end
    path.pop
    ordered[name] = member
  end
end
