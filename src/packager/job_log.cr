module Packager
  # :nodoc:
  #
  # Collects the output of a job that runs beside others.
  #
  # The file has no name on disk, so nothing is left behind however Packager
  # ends. Steps never get the file itself: one that opens `/dev/stdout` again
  # would empty it.
  class JobLog < IO
    def initialize
      @file = File.tempfile("packager-", ".log")
      @file.delete
    end

    def read(slice : Bytes) : Int32
      raise IO::Error.new("job logs are write-only")
    end

    def write(slice : Bytes) : Nil
      @file.write(slice)
    end

    def flush : Nil
      @file.flush
    end

    # Writes what the job has printed to *output*.
    def replay(output : IO) : Nil
      @file.rewind
      IO.copy(@file, output)
      output.flush
    end

    def close : Nil
      @file.close
    end

    def closed? : Bool
      @file.closed?
    end
  end
end
