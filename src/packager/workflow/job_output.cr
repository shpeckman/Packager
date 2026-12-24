require "./masker"

module Packager
  # :nodoc:
  #
  # Where a job and its steps print to.
  #
  # Steps write directly to the output of Packager if possible, which keeps
  # terminals working. Otherwise they write to pipes that are copied until the
  # job ends, so that a background process does not lose its output earlier.
  class JobOutput
    # Time to wait for the last output of a step while a background process
    # still holds it open.
    DRAIN = 2.seconds

    # One output that Packager and any number of pipes write to.
    #
    # Writing never raises. The first error is kept in `#failure`, and
    # everything after it is dropped.
    class Stream < IO
      getter target : IO
      getter failure : IO::Error?

      def initialize(@target : IO)
        @mutex = Mutex.new
        @open_line = false
      end

      def read(slice : Bytes) : Int32
        raise IO::Error.new("job output is write-only")
      end

      def write(slice : Bytes) : Nil
        @mutex.synchronize { put(slice) }
      end

      # Writes *line* on a line of its own, even after output without a final newline.
      def put_line(line : String) : Nil
        @mutex.synchronize { put("#{'\n' if @open_line}#{line}\n".to_slice) }
      end

      def flush : Nil
        @mutex.synchronize { put(Bytes.empty) }
      end

      # Notes that a step writes to the target directly.
      #
      # How that output ends is unknown, so the next `#put_line` starts a new line.
      def expose : Nil
        @mutex.synchronize { @open_line = true }
      end

      private def put(slice : Bytes) : Nil
        return if @failure
        @target.write(slice)
        @target.flush
        @open_line = slice.last != '\n'.ord unless slice.empty?
      rescue ex : IO::Error
        @failure = ex
      end
    end

    # Copies what one step writes to a stream.
    private class Relay
      getter writer : IO::FileDescriptor

      def initialize(stream : Stream, masker : Masker)
        @reader, @writer = IO.pipe
        @done = Channel(Nil).new(1)
        @finished = false
        reader = @reader
        done = @done
        # Steps that run although the output is gone must not fail because of it.
        dropped = !stream.failure.nil?
        spawn do
          target = masker.empty? ? stream : MaskedIO.new(stream, masker)
          buffer = Bytes.new(IO::DEFAULT_BUFFER_SIZE)
          begin
            while (size = reader.read(buffer)) > 0
              target.write(buffer[0, size])
              break if stream.failure && !dropped
            end
          rescue IO::Error
            # The job has ended, but a background process still has the pipe.
          end
          target.finish if target.is_a?(MaskedIO)
          reader.close
          done.send(nil)
        end
      end

      # Returns whether everything was copied within *patience*.
      def finished_within?(patience : Time::Span) : Bool
        return true if @finished
        select
        when @done.receive
          @finished = true
        when timeout(patience)
          false
        end
      end

      def close : Nil
        return if @finished
        @reader.close
        @done.receive
        @finished = true
      end
    end

    getter stdout : Stream
    getter stderr : Stream

    # With *piped*, steps never write to the outputs directly.
    def initialize(stdout : IO, stderr : IO, @masker : Masker, piped : Bool = false)
      @piped = piped || !@masker.empty? || !stdout.is_a?(IO::FileDescriptor) || !stderr.is_a?(IO::FileDescriptor)
      @stdout = Stream.new(stdout)
      # One pipe keeps the order of lines when both end up in the same place.
      @stderr = @piped && JobOutput.same_target?(stdout, stderr) ? @stdout : Stream.new(stderr)
      @relays = [] of Relay
      @writers = [] of IO::FileDescriptor
    end

    protected def self.same_target?(first : IO, second : IO) : Bool
      return true if first.same?(second)
      return false unless first.is_a?(IO::FileDescriptor) && second.is_a?(IO::FileDescriptor)
      first.info.same_file?(second.info)
    rescue IO::Error
      false
    end

    # Returns the first error from writing to one of the outputs.
    def failure : IO::Error?
      @stdout.failure || @stderr.failure
    end

    # Yields the descriptors for the standard output and error of a step, and
    # waits for the output afterwards.
    #
    # The block must call `#release` once the step has started.
    def connect(& : IO::FileDescriptor, IO::FileDescriptor -> T) : T forall T
      @stdout.flush
      @stderr.flush
      known = @relays.size
      begin
        output = descriptor(@stdout)
        errors = @stderr.same?(@stdout) ? output : descriptor(@stderr)
        yield output, errors
      ensure
        release
        patience = DRAIN
        @relays[known..].each { |relay| patience = Time::Span.zero unless relay.finished_within?(patience) }
      end
    end

    # Closes Packager's own copies of the pipe ends that belong to the step.
    def release : Nil
      @writers.each(&.close)
      @writers.clear
    end

    # Stops copying; background processes can no longer write afterwards.
    def close : Nil
      @relays.each(&.close)
      @relays.clear
    end

    private def descriptor(stream : Stream) : IO::FileDescriptor
      target = stream.target
      if target.is_a?(IO::FileDescriptor) && !@piped && !failure
        stream.expose
        return target
      end
      relay = Relay.new(stream, @masker)
      @relays << relay
      @writers << relay.writer
      relay.writer
    end
  end
end
