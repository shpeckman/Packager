require "./matrix"

module Packager
  # The values that replace `{matrix.KEY}` and `{input.NAME}` in the text of a workflow.
  # :nodoc:
  struct Placeholders
    private PATTERN = /\{(matrix|input)\.([^{}]*)\}/

    getter leg : Matrix::Leg
    getter inputs : Hash(String, String)

    def initialize(@leg : Matrix::Leg, @inputs : Hash(String, String) = {} of String => String)
    end

    # Both kinds are replaced in one pass, so inserted values are never expanded again.
    def expand(text : String, label : String) : String
      text.gsub(PATTERN) do |_, match|
        if match[1] == "matrix"
          @leg.fetch(match[2]) { raise Error.new("#{label} uses unknown matrix key #{match[2].inspect}") }
        else
          @inputs.fetch(match[2]) { raise Error.new("#{label} uses unknown input #{match[2].inspect}") }
        end
      end
    end
  end
end
