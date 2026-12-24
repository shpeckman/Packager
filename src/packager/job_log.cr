module Packager
  # Collects the output of a job that runs beside others.
  #
  # The file has no name on disk, so nothing is left behind however Packager
  # ends. Steps write to it directly, without a pipe.
  #
  # :nodoc:
  class JobLog
    getter writer : File

    def initialize
      @writer = File.tempfile("packager-", ".log")
      # Steps share the file offset, so no text may wait in a buffer.
      @writer.sync = true
      begin
        # A separate offset, because a process left behind may still be writing.
        @reader = File.open(@writer.path)
      ensure
        @writer.delete
      end
    end

    # Writes what the job has printed so far to *output*.
    def replay(output : IO) : Nil
      # Bounded for the same leftover process.
      IO.copy(@reader, output, @reader.size)
      output.flush
    end

    def close : Nil
      @writer.close
      @reader.close
    end
  end
end
