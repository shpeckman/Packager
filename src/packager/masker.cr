module Packager
  # Replaces secret values in text and output streams.
  class Masker
    MASK = "***"

    # Shorter lines of a multiline secret, such as a lone brace, stay readable.
    MINIMUM_LINE_SIZE = 4

    @patterns : Array(Bytes)

    # Masks each of *secrets*, and each line of those with several lines.
    def initialize(secrets : Enumerable(String))
      patterns = secrets.to_a.flat_map do |secret|
        lines = secret.lines.map(&.strip).select { |line| line.bytesize >= MINIMUM_LINE_SIZE }
        [secret, secret.chomp] + (secret.includes?('\n') ? lines : [] of String)
      end
      @patterns = patterns.reject(&.empty?).uniq!.map(&.to_slice)
      @starts = StaticArray(Bool, 256).new(false)
      @patterns.each { |pattern| @starts[pattern[0]] = true }
    end

    # Returns whether there is nothing to mask.
    def empty? : Bool
      @patterns.empty?
    end

    # Returns *text* with every secret replaced.
    def mask(text : String) : String
      return text if empty?
      String.build { |io| scan(text.to_slice, io, final: true) }
    end

    # :nodoc:
    #
    # Writes the masked *data* and returns how many bytes were consumed. The
    # rest may be the start of a secret and must be passed again with more data.
    def scan(data : Bytes, output : IO, final : Bool) : Int32
      literal = position = 0
      while position < data.size
        unless @starts[data[position]]
          position += 1
          next
        end
        stop = covered(data, position, final)
        break unless stop
        if stop == position
          position += 1
        else
          output.write(data[literal...position])
          output << MASK
          literal = position = stop
        end
      end
      output.write(data[literal...position])
      position
    end

    # Returns the end of the overlapping secrets that begin at *start*, *start*
    # itself if there are none, or `nil` if more data is needed to tell.
    private def covered(data : Bytes, start : Int32, final : Bool) : Int32?
      stop = position = start
      while position == start || position < stop
        rest = data[position..]
        @patterns.each do |pattern|
          if pattern.size <= rest.size
            stop = {stop, position + pattern.size}.max if rest[0, pattern.size] == pattern
          elsif !final && pattern[0, rest.size] == rest
            return
          end
        end
        position += 1
      end
      stop
    end
  end

  # Write-only stream that masks secrets, also those split between writes.
  class MaskedIO < IO
    def initialize(@output : IO, @masker : Masker)
      @pending = IO::Memory.new
    end

    def read(slice : Bytes) : NoReturn
      raise IO::Error.new("masked output is write-only")
    end

    def write(slice : Bytes) : Nil
      @pending.write(slice)
      drain(final: false)
    end

    def flush : Nil
      @output.flush
    end

    # Writes text that was held back as a possible start of a secret.
    def finish : Nil
      drain(final: true)
    end

    private def drain(final : Bool) : Nil
      data = @pending.to_slice
      consumed = @masker.scan(data, @output, final)
      rest = data[consumed..].dup
      @pending.clear
      @pending.write(rest)
      @output.flush
    end
  end
end
