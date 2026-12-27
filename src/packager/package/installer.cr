module Packager
  # Writes a self-extracting POSIX shell installer containing a tar.gz payload.
  module Installer
    PAYLOAD_MARKER = "__PACKAGER_PAYLOAD_BELOW__\n"

    # Writes the installer to *path*. *directories* and *files* are the relative
    # paths in *payload*. With a *platform*, it installs only on such machines.
    def self.write(path : String, payload : String, manifest : Manifest, directories : Array(String), files : Array(String), platform : String? = nil) : Nil
      prefix = shell_quote(manifest.installer.prefix)
      # The trailing slash keeps a path from completing the payload marker, and the
      # leading type keeps it from ending the here-document.
      entries = String.build do |list|
        directories.each { |entry| list << "d " << entry << "/\n" }
        files.each { |entry| list << "f " << entry << "/\n" }
      end.chomp
      script = <<-SCRIPT
      #!/bin/sh
      set -eu
      umask 022
      unset TAR_OPTIONS GZIP ZIPOPT UNZIP ZIPINFO
      LC_ALL=C
      TZ=UTC
      export LC_ALL TZ

      program=${0##*/}
      prefix=#{prefix}
      platform=#{platform}
      mode=install
      force=false
      receipt=share/packager/#{manifest.name}.receipt
      receipt_header="packager receipt 1"

      usage() {
        cat <<EOF
      Usage: $program [--prefix DIRECTORY] [--force]
             $program --uninstall [--prefix DIRECTORY]
             $program --list
             $program --verify

      Install #{manifest.name} #{manifest.version}.
        --prefix DIRECTORY  Override the configured absolute installation prefix
        --force             Replace changed files and files of other origin
        --uninstall         Remove the unchanged files of the recorded installation
        --list              List packaged files without installing
        --verify            Verify the embedded archive without installing
        --help              Show this help
      EOF
      }

      while [ "$#" -gt 0 ]; do
        case "$1" in
          --prefix)
            if [ "$#" -lt 2 ]; then
              echo "$program: --prefix requires a directory" >&2
              exit 2
            fi
            prefix=$2
            shift 2
            ;;
          --force)
            force=true
            shift
            ;;
          --uninstall)
            mode=uninstall
            shift
            ;;
          --list)
            mode=list
            shift
            ;;
          --verify)
            mode=verify
            shift
            ;;
          --help)
            usage
            exit 0
            ;;
          *)
            echo "$program: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
        esac
      done

      if [ "$mode" = uninstall ] && [ "$force" = true ]; then
        echo "$program: --force cannot be used with --uninstall, which keeps changed files" >&2
        exit 2
      fi

      # A trailing slash would hide that the prefix is a symbolic link.
      while [ "$prefix" != / ] && [ "${prefix%/}" != "$prefix" ]; do
        prefix=${prefix%/}
      done

      payload() {
        tail -n +__PAYLOAD_LINE__ "$0"
      }

      # Prints "d PATH/" for each packaged directory and "f PATH/" for each file.
      entries() {
        cat <<'__PACKAGER_ENTRIES_END__'
      #{entries}
      __PACKAGER_ENTRIES_END__
      }

      check_destination() {
        relative=$1
        case "$relative" in
          ""|.|..|/*|../*|*/../*|*/..)
            printf '%s\n' "$program: unsafe archive path: $relative" >&2
            exit 1
            ;;
        esac
        current=$prefix
        old_ifs=$IFS
        IFS='/'
        set -f
        for component in $relative; do
          case "$component" in
            ""|.) continue ;;
          esac
          current=$current/$component
          if [ -L "$current" ]; then
            printf '%s\n' "$program: destination contains a symbolic link: $current" >&2
            exit 1
          fi
        done
        set +f
        IFS=$old_ifs
      }

      # Fails when the entry cannot be created or a file would take the place of a
      # directory, and adds an existing file that it would replace to the conflicts.
      check_conflict() {
        existing=$prefix/$2
        parent=${existing%/*}
        parent=${parent:-/}
        if [ "$1" = f ] || [ ! -d "$existing" ]; then
          if [ -d "$parent" ] && { [ ! -w "$parent" ] || [ ! -x "$parent" ]; }; then
            echo "$program: cannot write to $parent; rerun with suitable permissions" >&2
            exit 1
          fi
        fi
        if [ "$1" = f ] && [ -d "$existing" ]; then
          printf '%s\n' "$program: a directory is in the place of a packaged file: $existing" >&2
          exit 1
        fi
        if [ -e "$existing" ] && [ ! -d "$existing" ] && ! owned "$2" && ! packaged "$2"; then
          printf '  %s\n' "$existing" >> "$work/conflicts"
        fi
      }

      # Succeeds when no symbolic link or unsafe component is in the path.
      safe() {
        (check_destination "$1") 2>/dev/null
      }

      checksum() {
        line=$({ sha256sum < "$1"; } 2>/dev/null) || return 1
        printf '%s' "${line%% *}"
      }

      # Copies the receipt of the previous installation to the workspace. It has a line
      # "f SHA256 PATH" for each file and "d PATH/" for each directory that was created.
      load_receipt() {
        : > "$work/receipt"
        safe "$receipt" && [ -f "$prefix/$receipt" ] && [ -r "$prefix/$receipt" ] || return 0
        IFS= read -r header < "$prefix/$receipt" || return 0
        [ "$header" = "$receipt_header" ] || return 0
        cat "$prefix/$receipt" > "$work/receipt"
      }

      # Succeeds for a file of the previous installation that has not changed since.
      owned() {
        [ -s "$work/receipt" ] && [ -f "$prefix/$1" ] || return 1
        sum=$(checksum "$prefix/$1") || return 1
        grep -Fxq -e "f $sum $1" "$work/receipt"
      }

      # Succeeds for a file that already has the packaged content, as after an
      # interrupted installation. The payload is unpacked for the first such check.
      packaged() {
        [ -f "$prefix/$1" ] || return 1
        if [ ! -d "$work/unpacked" ]; then
          mkdir "$work/unpacked" || return 1
          payload | tar -xzf - -C "$work/unpacked" 2>/dev/null || :
        fi
        sum=$(checksum "$prefix/$1") || return 1
        expected=$(checksum "$work/unpacked/$1") || return 1
        [ "$sum" = "$expected" ]
      }

      # Succeeds when another package has recorded the file that owned() checked last.
      shared() {
        for other in "$prefix"/share/packager/*.receipt; do
          [ "$other" != "$prefix/$receipt" ] && [ -f "$other" ] || continue
          if grep -Fxq -e "f $sum $1" "$other"; then
            return 0
          fi
        done
        return 1
      }

      # Removes the recorded files that are not in the entries of this package. Changed
      # files stay and are listed; files that cannot be removed stay recorded.
      remove_files() {
        while IFS= read -r entry; do
          case "$entry" in
            "f "*) ;;
            *) continue ;;
          esac
          relative=${entry#f * }
          if grep -Fxq -e "f $relative/" "$work/entries"; then
            continue
          fi
          existing=$prefix/$relative
          if [ ! -L "$existing" ] && { [ ! -e "$existing" ] || [ -d "$existing" ]; }; then
            continue
          fi
          if ! safe "$relative" || ! owned "$relative"; then
            printf '  %s\\n' "$existing" >> "$work/changed"
          elif ! shared "$relative" && ! rm -f "$prefix/$relative"; then
            printf '%s\\n' "$entry" >> "$work/files"
          fi
        done < "$work/receipt"
        if [ -s "$work/changed" ]; then
          {
            echo "$program: these files were changed and stay:"
            cat "$work/changed"
          } >&2
        fi
      }

      # Removes the recorded directories that are empty, the deepest first.
      remove_directories() {
        sort -r "$work/receipt" | while IFS= read -r entry; do
          case "$entry" in
            "d "*) ;;
            *) continue ;;
          esac
          if grep -Fxq -e "$entry" "$work/entries"; then
            continue
          fi
          relative=${entry#d }
          relative=${relative%/}
          if safe "$relative"; then
            rmdir "$prefix/$relative" 2>/dev/null || :
          fi
        done
      }

      # Records the installed files, and the directories that an installation created.
      write_receipt() {
        safe "$receipt" && safe "$receipt.new" && [ ! -d "$prefix/$receipt" ] || return 1
        command -v sha256sum >/dev/null 2>&1 || return 1
        for directory in share share/packager; do
          if [ ! -d "$prefix/$directory" ]; then
            mkdir "$prefix/$directory" 2>/dev/null || return 1
            printf 'd %s/\\n' "$directory" >> "$work/directories"
          fi
        done
        while IFS= read -r entry; do
          case "$entry" in
            "d "*)
              if [ -d "$prefix/${entry#d }" ]; then
                printf '%s\\n' "$entry" >> "$work/directories"
              fi
              ;;
          esac
        done < "$work/receipt"
        while IFS= read -r entry; do
          case "$entry" in
            "f "*) ;;
            *) continue ;;
          esac
          relative=${entry#f }
          relative=${relative%/}
          sum=$(checksum "$prefix/$relative") || return 1
          printf 'f %s %s\\n' "$sum" "$relative" >> "$work/files"
        done < "$work/entries"
        # Renamed into place, so that an interruption leaves a complete receipt.
        {
          echo "$receipt_header"
          sort -u "$work/directories"
          cat "$work/files"
        } 2>/dev/null > "$prefix/$receipt.new" || return 1
        chmod 644 "$prefix/$receipt.new" && mv -f "$prefix/$receipt.new" "$prefix/$receipt"
      }

      # Creates only the missing directories, because tar would change the mode, time
      # and owner of existing ones. The archive contains no directories.
      extract() {
        while IFS= read -r entry; do
          case "$entry" in
            "d "*) ;;
            *) continue ;;
          esac
          directory=$prefix/${entry#d }
          directory=${directory%/}
          if [ ! -d "$directory" ]; then
            rm -f "$directory" && mkdir "$directory" || return 1
          fi
        done < "$work/entries"
        payload | tar -xzf - -C "$prefix"
      }

      # Checks the prefix, creates the workspace and loads the previous receipt.
      prepare() {
        case "$prefix" in
          /*) ;;
          *)
            echo "$program: installation prefix must be absolute: $prefix" >&2
            exit 2
            ;;
        esac
        if ! work=$(mktemp -d "${TMPDIR:-/tmp}/packager-installer.XXXXXXXX"); then
          echo "$program: cannot create a private installer workspace" >&2
          exit 1
        fi
        trap 'rm -rf "$work"' EXIT
        trap 'exit 1' HUP INT TERM
        if [ -L "$prefix" ]; then
          echo "$program: installation prefix must not be a symbolic link: $prefix" >&2
          exit 1
        fi
        load_receipt
        for list in directories files entries conflicts changed; do
          : > "$work/$list"
        done
      }

      if [ "$mode" != uninstall ] && ! command -v tar >/dev/null 2>&1; then
        echo "$program: required tool not found: tar" >&2
        exit 1
      fi

      case "$mode" in
        list)
          entries | sed -n 's|^d |./|p'
          payload | tar -tzf -
          ;;
        verify)
          payload | tar -tzf - >/dev/null
          echo "#{manifest.name} #{manifest.version}: embedded archive is valid"
          ;;
        install)
          if [ -n "$platform" ]; then
            machine=$(uname -m)
            case "$machine" in
              amd64) machine=x86_64 ;;
              arm64) machine=aarch64 ;;
            esac
            if [ "$machine" != "$platform" ]; then
              echo "$program: this package is for $platform, but this machine is $machine" >&2
              exit 1
            fi
          fi
          prepare
          if ! payload | tar -tzf - >/dev/null; then
            if ! command -v gzip >/dev/null 2>&1; then
              echo "$program: required tool not found: gzip" >&2
              exit 1
            fi
            echo "$program: embedded archive is invalid; installation aborted" >&2
            exit 1
          fi
          entries > "$work/entries"
          while IFS= read -r entry; do
            relative=${entry#? }
            relative=${relative%/}
            check_destination "$relative"
            check_conflict "${entry%% *}" "$relative"
            if [ "${entry%% *}" = d ] && [ ! -d "$prefix/$relative" ]; then
              printf '%s\\n' "$entry" >> "$work/directories"
            fi
          done < "$work/entries"
          if [ "$force" = false ] && [ -s "$work/conflicts" ]; then
            {
              echo "$program: these files already exist:"
              cat "$work/conflicts"
              echo "Nothing was installed. Use --force to replace them."
            } >&2
            exit 1
          fi
          if ! mkdir -p "$prefix"; then
            echo "$program: cannot create $prefix; rerun with suitable permissions" >&2
            exit 1
          fi
          if [ ! -w "$prefix" ]; then
            echo "$program: cannot write to $prefix; rerun with suitable permissions" >&2
            exit 1
          fi
          if ! extract; then
            echo "$program: the installation in $prefix is incomplete; run the installer again, with --force if it lists existing files" >&2
            exit 1
          fi
          if command -v sha256sum >/dev/null 2>&1; then
            remove_files
            remove_directories
          fi
          if ! write_receipt; then
            echo "$program: cannot record the installation in $prefix/$receipt; upgrades will need --force" >&2
          fi
          echo "Installed #{manifest.name} #{manifest.version} to $prefix"
          ;;
        uninstall)
          if ! command -v sha256sum >/dev/null 2>&1; then
            echo "$program: required tool not found: sha256sum" >&2
            exit 1
          fi
          prepare
          if [ ! -s "$work/receipt" ]; then
            echo "$program: no installation of #{manifest.name} is recorded in $prefix; nothing was removed" >&2
            exit 1
          fi
          remove_files
          if [ -s "$work/files" ] || ! rm -f "$prefix/$receipt"; then
            echo "$program: #{manifest.name} is not completely removed from $prefix; rerun with suitable permissions" >&2
            exit 1
          fi
          remove_directories
          echo "Uninstalled #{manifest.name} from $prefix"
          ;;
      esac
      exit 0
      __PACKAGER_PAYLOAD_BELOW__
      SCRIPT

      # Crystal heredocs omit the final newline; the archive must start on a new line.
      script += '\n'
      payload_line = script.lines.size + 1
      # Only the first match: a packaged path may contain the same text.
      script = script.sub(%(tail -n +__PAYLOAD_LINE__ "$0"), %(tail -n +#{payload_line} "$0"))
      File.open(path, "w") do |output|
        output.print(script)
        File.open(payload, "r") { |input| IO.copy(input, output) }
      end
      File.chmod(path, 0o755)
    end

    # Returns the packaged directories as `./PATH/`; empty for installers that
    # have them in their archive.
    def self.directories(path : String) : Array(String)
      directories = [] of String
      inside = false
      File.each_line(path) do |line|
        break if line == PAYLOAD_MARKER.strip
        if inside
          break if line == "__PACKAGER_ENTRIES_END__"
          directories << "./#{line.lchop("d ").rchop('/')}/" if line.starts_with?("d ")
        elsif line.ends_with?("<<'__PACKAGER_ENTRIES_END__'")
          inside = true
        end
      end
      directories
    end

    # Returns the byte offset of an installer's embedded tar.gz stream.
    def self.payload_offset(path : String) : Int64
      buffer = Bytes.new(64 * 1024)
      carry = Bytes.new(0)
      position = 0_i64
      File.open(path, "r") do |file|
        loop do
          count = file.read(buffer)
          break if count == 0
          combined = Bytes.new(carry.size + count)
          combined.copy_from(carry)
          combined[carry.size, count].copy_from(buffer[0, count])
          if index = String.new(combined).byte_index(PAYLOAD_MARKER)
            return position - carry.size + index + PAYLOAD_MARKER.bytesize
          end
          keep = {PAYLOAD_MARKER.bytesize - 1, combined.size}.min
          carry = combined[combined.size - keep, keep].clone
          position += count
        end
      end
      raise Error.new("installer payload marker not found: #{path}")
    end

    private def self.shell_quote(value : String) : String
      "'" + value.gsub("'", "'\"'\"'") + "'"
    end
  end
end
