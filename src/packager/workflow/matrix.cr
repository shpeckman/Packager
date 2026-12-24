require "../error"

module Packager
  # Expands the matrix of a workflow into the variants to run.
  #
  # :nodoc:
  module Matrix
    # One value per matrix key.
    alias Leg = Hash(String, String)

    # Largest number of variants of one workflow.
    LIMIT = 256

    KEY         = /\A[A-Za-z_][A-Za-z0-9_-]*\z/
    PLACEHOLDER = /\{matrix\.([^{}]*)\}/

    # Returns every combination, the first key varying slowest. An empty matrix has one empty leg.
    def self.legs(matrix : Hash(String, Array(String))) : Array(Leg)
      matrix.reduce([Leg.new]) do |legs, (key, values)|
        legs.flat_map { |leg| values.map { |value| leg.merge({key => value}) } }
      end
    end

    # Returns the text that tells the jobs of one workflow apart, empty for an empty leg.
    def self.suffix(leg : Leg) : String
      return "" if leg.empty?
      " (#{leg.join(", ") { |key, value| "#{key}=#{value}" }})"
    end

    # Replaces the placeholders in *text*. Values are not expanded again.
    def self.expand(text : String, leg : Leg, label : String) : String
      text.gsub(PLACEHOLDER) do |_, match|
        leg.fetch(match[1]) { raise Error.new("#{label} uses unknown matrix key #{match[1].inspect}") }
      end
    end

    # Raises `Error` when *matrix* cannot be expanded.
    def self.validate!(matrix : Hash(String, Array(String)), label : String) : Nil
      size = 1
      matrix.each do |key, values|
        unless key.matches?(KEY)
          raise Error.new("#{label} matrix key must start with a letter or '_' and contain only alphanumerics, '_' or '-': #{key.inspect}")
        end
        raise Error.new("#{label} matrix key #{key.inspect} must have at least one value") if values.empty?
        raise Error.new("#{label} matrix key #{key.inspect} has duplicate values") if values.uniq.size != values.size
        if values.any?(&.matches?(/[\0\r\n]/))
          raise Error.new("#{label} matrix key #{key.inspect} must not contain null bytes or line breaks")
        end
        # Checked per key, so the product cannot overflow.
        if values.size > LIMIT || (size *= values.size) > LIMIT
          raise Error.new("#{label} matrix must not have more than #{LIMIT} combinations")
        end
      end
    end
  end
end
