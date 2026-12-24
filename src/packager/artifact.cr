module Packager
  # Lists and validates generated artifacts and their checksum sidecars.
  module Artifact
    record Inspection, path : String, bytes : Int64, sha256 : String, entries : Array(String)

    def self.inspect(path : String) : Inspection
      ensure_artifact!(path)
      entries = case type(path)
                when "tar.gz"
                  Command.run!("tar", ["-tzf", path], env: Command::ARCHIVE_ENV).lines
                when "zip"
                  Command.run!("unzip", ["-Z1", path], env: Command::ARCHIVE_ENV).lines
                when "run"
                  Installer.directories(path) + installer_listing(path).lines
                else
                  raise Error.new("unsupported artifact: #{path}")
                end
      Inspection.new(path, File.size(path), Checksum.file(path), entries)
    end

    # Verifies archive integrity and, when present, the SHA-256 sidecar.
    #
    # Returns `false` when the sidecar is absent, or raises `Error` if *require_checksum* is `true`.
    def self.verify(path : String, require_checksum : Bool = false) : Bool
      ensure_artifact!(path)
      File.open(File::NULL, "w") do |null|
        case type(path)
        when "tar.gz"
          Command.run!("tar", ["-tzf", path], env: Command::ARCHIVE_ENV, stdout: null)
        when "zip"
          Command.run!("unzip", ["-tqq", path], env: Command::ARCHIVE_ENV, stdout: null)
        when "run"
          installer_listing(path, null)
        else
          raise Error.new("unsupported artifact: #{path}")
        end
      end

      sidecar = path + ".sha256"
      unless File.file?(sidecar)
        raise Error.new("checksum sidecar not found: #{sidecar}") if require_checksum
        return false
      end
      fields = File.read(sidecar).strip.split(/\s+/)
      unless fields.size == 2 && fields[0].matches?(/\A[0-9a-f]{64}\z/)
        raise Error.new("invalid checksum sidecar: #{sidecar}")
      end
      unless fields[1] == File.basename(path)
        raise Error.new("checksum sidecar names #{fields[1].inspect}, expected #{File.basename(path).inspect}")
      end
      actual = Checksum.file(path)
      unless actual == fields[0]
        raise Error.new("checksum mismatch for #{path}: expected #{fields[0]}, got #{actual}")
      end
      true
    end

    private def self.installer_listing(path : String, stdout : IO? = nil) : String
      offset = Installer.payload_offset(path)
      File.open(path, "r") do |payload|
        payload.seek(offset)
        Command.run!("tar", ["-tzf", "-"], input: payload, env: Command::ARCHIVE_ENV, stdout: stdout)
      end
    end

    private def self.ensure_artifact!(path : String) : Nil
      raise Error.new("artifact not found: #{path}") unless File.file?(path)
    end

    private def self.type(path : String) : String?
      return "tar.gz" if path.ends_with?(".tar.gz")
      return "zip" if path.ends_with?(".zip")
      return "run" if path.ends_with?(".run")
      nil
    end
  end
end
