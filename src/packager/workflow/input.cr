require "json"
require "json-schema"
require "./matrix"

module Packager
  class Workflow
    # A value given to a workflow with `packager run NAME --input NAME=VALUE`.
    class Input
      include JSON::Serializable
      include JSON::Serializable::Strict

      @[JSON::Field(description: "What the value is for, shown by packager run --list")]
      property description : String?

      @[JSON::Field(description: "Value used when none is given; without it the input is required")]
      property default : String?

      def initialize(@description : String? = nil, @default : String? = nil)
      end

      # :nodoc:
      def self.validate!(inputs : Hash(String, Input), label : String) : Nil
        inputs.each do |name, input|
          unless name.matches?(Matrix::KEY)
            raise Error.new("#{label} input must start with a letter or '_' and contain only alphanumerics, '_' or '-': #{name.inspect}")
          end
          input.default.try { |value| validate_value!(name, value, label) }
        end
      end

      # Values for checking a manifest: a required input stands for itself.
      # :nodoc:
      def self.samples(inputs : Hash(String, Input)) : Hash(String, String)
        inputs.to_h { |name, input| {name, input.default || "{input.#{name}}"} }
      end

      # Returns the value of every declared input; *given* may name inputs of other workflows.
      # :nodoc:
      def self.values(inputs : Hash(String, Input), given : Hash(String, String), label : String) : Hash(String, String)
        inputs.to_h do |name, input|
          value = given[name]? || input.default ||
                  raise Error.new("#{label} needs the input #{name.inspect}; pass --input #{name}=VALUE")
          validate_value!(name, value, label)
          {name, value}
        end
      end

      private def self.validate_value!(name : String, value : String, label : String) : Nil
        return unless value.matches?(/[\0\r\n]/)
        raise Error.new("#{label} input #{name.inspect} must not contain line breaks or NUL")
      end
    end
  end
end
