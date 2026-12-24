module Packager
  # Writes a self-extracting POSIX shell installer containing a tar.gz payload.
  module Installer
    PAYLOAD_MARKER = "__PACKAGER_PAYLOAD_BELOW__\n"

    def self.write(path : String, payload : String, manifest : Manifest) : Nil
      prefix = shell_quote(manifest.installer.prefix)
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
      mode=install

      usage() {
        cat <<EOF
      Usage: $program [--prefix DIRECTORY]
             $program --list
             $program --verify

      Install #{manifest.name} #{manifest.version}.
        --prefix DIRECTORY  Override the configured absolute installation prefix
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

      payload() {
        tail -n +__PAYLOAD_LINE__ "$0"
      }

      check_destination() {
        relative=$1
        case "$relative" in
          ""|.|..|/*|../*|*/../*|*/..)
            echo "$program: unsafe archive path: $relative" >&2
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
            echo "$program: destination contains a symbolic link: $current" >&2
            exit 1
          fi
        done
        set +f
        IFS=$old_ifs
      }

      case "$mode" in
        list)
          payload | tar -tzf -
          ;;
        verify)
          payload | tar -tzf - >/dev/null
          echo "#{manifest.name} #{manifest.version}: embedded archive is valid"
          ;;
        install)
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
          if ! payload | tar -tzf - > "$work/listing"; then
            echo "$program: embedded archive is invalid; installation aborted" >&2
            exit 1
          fi
          while IFS= read -r entry; do
            relative=${entry#./}
            relative=${relative%/}
            check_destination "$relative"
          done < "$work/listing"
          if ! mkdir -p "$prefix"; then
            echo "$program: cannot create $prefix; rerun with suitable permissions" >&2
            exit 1
          fi
          if [ -L "$prefix" ]; then
            echo "$program: installation prefix must not be a symbolic link: $prefix" >&2
            exit 1
          fi
          if [ ! -w "$prefix" ]; then
            echo "$program: cannot write to $prefix; rerun with suitable permissions" >&2
            exit 1
          fi
          payload | tar -xzf - -C "$prefix"
          echo "Installed #{manifest.name} #{manifest.version} to $prefix"
          ;;
      esac
      exit 0
      __PACKAGER_PAYLOAD_BELOW__
      SCRIPT

      # Crystal heredocs omit the final newline; the archive must start on a new line.
      script += '\n'
      payload_line = script.lines.size + 1
      script = script.gsub("__PAYLOAD_LINE__", payload_line.to_s)
      File.open(path, "w") do |output|
        output.print(script)
        File.open(payload, "r") { |input| IO.copy(input, output) }
      end
      File.chmod(path, 0o755)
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
