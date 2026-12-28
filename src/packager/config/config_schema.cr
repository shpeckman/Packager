require "json-schema"

module Packager
  # :nodoc:
  module ConfigSchema
    INTERVAL = /\A([1-9][0-9]{0,5})([smh])\z/

    # Returns the JSON Schema of the user configuration.
    def self.document : JSON::Any
      JSON.parse({
        "$schema":            ManifestSchema::DIALECT,
        title:                "Packager user configuration",
        type:                 ["object", "null"],
        additionalProperties: false,
        properties:           {
          run: section({
            jobs:      {type: "integer", minimum: 1, maximum: Int32::MAX, description: "Jobs that run at the same time"},
            container: {type: "string", pattern: "^[^\\s-]\\S*$", description: "Image for the steps of clean runs"},
            status:    {type: "boolean", description: "Report clean runs as commit statuses"},
          }),
          runner: section({
            interval: {type: "string", pattern: "^[1-9][0-9]{0,5}[smh]$", description: "Time between two looks at the remote, such as 30s, 5m or 1h"},
          }),
          init: section({
            formats: {type: "array", items: {enum: Builder::FORMATS}, minItems: 1, uniqueItems: true, description: "Artifact formats of new manifests"},
          }),
          package: section({
            command: {type: "array", items: {type: "string"}, minItems: 1, description: "Program and arguments that packager package starts to release a project"},
          }),
          pre_commit: {
            type:        ["array", "null"],
            description: "Commands of the pre-commit hook, each a program and its arguments",
            items:       {type: "array", items: {type: "string"}, minItems: 1},
          },
        },
      }.to_json)
    end

    # Returns the violations in *document*.
    def self.validate(document : JSON::Any) : Array(JSON::Schema::Error)
      JSON::Schema::Validator.new(self.document).validate(document)
    end

    private def self.section(properties)
      {type: ["object", "null"], additionalProperties: false, properties: properties}
    end
  end
end
