require "../error"
require "./git"
require "./hook_file"

# The git hook that runs workflows for every push.
module Packager::PushHook
  # The whole hook: one command of plain and quoted words, as `Process.quote_posix` writes them.
  private PATTERN = /\A#!\/bin\/sh\n#{Regex.escape(HookFile::MARKER)}\nexec #{HookFile::WORD} hook pre-push(?: #{HookFile::WORD})* --(?: #{HookFile::WORD})? #{HookFile::WORD} "\$@"\n\z/

  # Installs the hook for the repository of *project* and returns its path.
  #
  # Without a *workflow*, the hook follows the `pushes` rules of the manifest.
  # The hook runs *packager* with *arguments*, followed by *workflow*, the
  # project path and the remote. Raises `Error` instead of replacing a hook
  # that Packager did not install, or that was changed since, or writing to hooks shared by all repositories.
  def self.install(project : String, workflow : String?, packager : String, arguments : Array(String)) : String
    root = File.realpath(project)
    directory = Git.locate(root)[1].presence || "."
    command = [packager, "hook", "pre-push"] + arguments + ["--", workflow, directory].compact
    file(root).install(Process.quote_posix(command), "add the workflow to it or remove it first")
  end

  # Removes the hook from the repository of *project* and returns its path.
  #
  # Raises `Error` when there is no hook, Packager did not install it or it was changed since.
  def self.uninstall(project : String) : String
    file(File.realpath(project)).uninstall
  end

  alias Origin = HookFile::Origin

  # The `pre-push` hook of a repository.
  #
  # *workflow* and *project* are only known for a hook of `Origin::Packager`;
  # there, a missing *workflow* means that the hook follows the push rules of the manifest.
  record Installed, path : String, origin : Origin, workflow : String?, project : String?

  # Returns the `pre-push` hook of the repository that contains *project*, or `nil` when it has none.
  def self.installed(project : String) : Installed?
    root = File.realpath(project)
    top = Git.locate(root)[0]
    hook = file(root)
    return unless hook.exists?
    origin = hook.origin
    return Installed.new(hook.path, origin, nil, nil) unless origin.packager?

    # The command ends with: -- [WORKFLOW] DIRECTORY "$@". A quoted word may contain newlines.
    words = Process.parse_arguments_posix(File.read(hook.path).partition("\n#{HookFile::MARKER}\n")[2])
    workflow = words[-3] unless words[-3] == "--"
    Installed.new(hook.path, origin, workflow, Path[top].join(words[-2]).normalize.to_s)
  end

  # A pushed ref of the remote and the commit it is to point to.
  #
  # *base* is the commit it pointed to before, or `nil` when the ref is new or
  # the repository does not have that commit.
  record Update, ref : String, id : String, commit : String, base : String? = nil

  # Returns the updates in the *input* git gives a pre-push hook.
  #
  # Deleted refs and tags that do not point to a commit are left out.
  def self.updates(root : String, input : IO) : Array(Update)
    updates = [] of Update
    input.each_line do |line|
      next if line.blank?
      # LOCAL_REF LOCAL_ID REMOTE_REF REMOTE_ID, where LOCAL_REF may be an expression with spaces.
      words = line.split(' ')
      raise Error.new("unexpected pre-push input: #{line.inspect}") if words.size < 4
      id, ref = words[-3], words[-2]
      next if id.each_char.all?('0')
      # A tag may name a tree or a file, which no workflow can check out.
      next unless Git.object_type(root, id) == "commit"
      commit = Git.commit?(root, id) || raise Error.new("could not read the pushed commit #{id}")
      # All zeros, which stand for a new ref, name no commit.
      updates << Update.new(ref, id, commit, Git.commit?(root, words[-1]))
    end
    updates
  end

  # Returns the files that *update* changes on the remote, relative to the top
  # of the repository, for `PushRule#match?`.
  #
  # A renamed file counts with both paths. Returns `nil` without an
  # `Update#base`, because the changes are unknown then.
  def self.changed_paths(root : String, update : Update) : Array(String)?
    base = update.base || return
    Git.run(root, "diff-tree", "-r", "-z", "--name-only", "--no-renames", "--no-relative", base, update.commit).split('\0', remove_empty: true)
  end

  private def self.file(root : String) : HookFile
    HookFile.new(root, "pre-push", PATTERN)
  end
end
