module Packager
  # Reads which machine an ELF file was built for.
  module Elf
    # File class, byte order and machine number of the 64-bit little-endian platforms.
    private PLATFORMS = {
      {2_u8, 1_u8, 62_u16}  => "x86_64",
      {2_u8, 1_u8, 183_u16} => "aarch64",
      {2_u8, 1_u8, 243_u16} => "riscv64",
    }

    # Returns the platform of the file at *path* as `uname -m` names it, or `nil` when it is not an ELF file.
    #
    # Other machines are described by their number in the ELF header.
    def self.platform(path : String) : String?
      header = Bytes.new(20)
      return unless File.open(path, &.read_fully?(header))
      return unless header[0, 4] == Bytes[0x7f, 0x45, 0x4c, 0x46]
      order = header[5] == 2 ? IO::ByteFormat::BigEndian : IO::ByteFormat::LittleEndian
      machine = order.decode(UInt16, header[18, 2])
      PLATFORMS[{header[4], header[5], machine}]? || "#{header[4] == 1 ? 32 : 64}-bit ELF machine #{machine}"
    end
  end
end
