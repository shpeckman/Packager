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
    #
    # The first *open* bytes belong to a secret whose mask was written by an
    # earlier call; the second returned number is the value for the next call.
    def scan(data : Bytes, output : IO, final : Bool, open : Int32 = 0) : {Int32, Int32}
      # Everything before *stop* has been written, as text or as a mask.
      stop = open
      position = 0
      while position < data.size
        if @starts[data[position]]
          size = match(data[position..], final)
          break unless size
          if size > 0
            if position >= stop
              output.write(data[stop...position])
              output << MASK
            end
            stop = {stop, position + size}.max
          end
        end
        position += 1
      end
      if position > stop
        output.write(data[stop...position])
        stop = position
      end
      {position, stop - position}
    end

    # Returns the size of the longest secret at the start of *data*, or `nil`
    # if more data is needed to tell.
    private def match(data : Bytes, final : Bool) : Int32?
      size = 0
      @patterns.each do |pattern|
        if pattern.size <= data.size
          size = pattern.size if pattern.size > size && data[0, pattern.size] == pattern
        elsif !final && pattern[0, data.size] == data
          return
        end
      end
      size
    end
  end

  # Write-only stream that masks secrets, also those split between writes.
  class MaskedIO < IO
    def initialize(@output : IO, @masker : Masker)
      @pending = IO::Memory.new
      @masked = IO::Memory.new
      @open = 0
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
      consumed, @open = @masker.scan(data, @masked, final, @open)
      rest = data[consumed..].dup
      @pending.clear
      @pending.write(rest)
      # A single write keeps the text together when several streams share the output.
      @output.write(@masked.to_slice) unless @masked.empty?
      @masked.clear
      @output.flush
    end
  end
end
