require "digest/sha256"

module Packager
  # Calculates SHA-256 digests without loading artifacts into memory.
  module Checksum
    def self.file(path : String) : String
      digest = Digest::SHA256.new
      buffer = Bytes.new(64 * 1024)
      File.open(path, "r") do |file|
        loop do
          count = file.read(buffer)
          break if count == 0
          digest.update(buffer[0, count])
        end
      end
      digest.final.hexstring
    end
  end
end
