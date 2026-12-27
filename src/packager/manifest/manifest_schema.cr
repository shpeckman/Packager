require "json-schema"

module Packager
  # Builds and validates the JSON Schema representation of `Manifest`.
  module ManifestSchema
    DIALECT = "https://json-schema.org/draft/2020-12/schema"

    # Returns the draft 2020-12 schema for `packager.json`.
    def self.document : JSON::Any
      schema = JSON.parse(Manifest.json_schema.to_json)
      root = schema.as_h
      root["$schema"] = JSON::Any.new(DIALECT)
      root["title"] = JSON::Any.new("Packager manifest")
      root["additionalProperties"] = JSON::Any.new(false)
      root["required"] = string_array(["name", "version"])

      properties = root["properties"].as_h
      properties["$schema"].as_h["format"] = JSON::Any.new("uri-reference")
      formats = properties["formats"].as_h
      formats["items"] = JSON.parse({type: "string", enum: Builder::FORMATS}.to_json)
      formats["minItems"] = JSON::Any.new(1_i64)
      formats["uniqueItems"] = JSON::Any.new(true)
      platforms = properties["platforms"].as_h
      platforms["items"] = JSON.parse({type: "string", enum: Builder::PLATFORMS}.to_json)
      platforms["uniqueItems"] = JSON::Any.new(true)
      constrain_patterns(properties["files"], min_items: true)
      constrain_patterns(properties["excludes"])

      dependencies = properties["dependencies"].as_h
      dependencies["additionalProperties"] = JSON::Any.new(false)
      dependencies.delete("required")
      mapping = dependencies["properties"].as_h["files"].as_h["items"].as_h
      mapping["additionalProperties"] = JSON::Any.new(false)

      actions = properties["actions"].as_h
      actions["additionalProperties"] = JSON::Any.new(false)
      actions.delete("required")
      actions["properties"].as_h.each_value do |commands|
        constrain_command(commands.as_h["items"])
      end

      constrain_workflows(properties["workflows"])
      constrain_pushes(properties["pushes"])

      installer = properties["installer"].as_h
      installer["additionalProperties"] = JSON::Any.new(false)
      installer.delete("required")
      schema
    end

    # Returns all schema violations in *document*.
    def self.validate(document : JSON::Any) : Array(JSON::Schema::Error)
      JSON::Schema::Validator.new(document()).validate(document)
    end

    private VARIABLE_NAME = "^(?!#{Workflow::RESERVED_PREFIX})[^=]+$"

    private def self.constrain_pushes(schema : JSON::Any) : Nil
      rule = schema["items"].as_h
      rule["additionalProperties"] = JSON::Any.new(false)
      rule["required"] = string_array(["refs", "workflows"])
      {"refs", "workflows"}.each do |name|
        list = rule["properties"][name].as_h
        list["minItems"] = JSON::Any.new(1_i64)
        list["uniqueItems"] = JSON::Any.new(true)
      end
      rule["properties"]["refs"]["items"].as_h["pattern"] = JSON::Any.new("^refs/")
    end

    private def self.constrain_workflows(schema : JSON::Any) : Nil
      workflows = schema.as_h
      workflows["propertyNames"] = JSON.parse({pattern: "^[A-Za-z0-9][A-Za-z0-9._-]*$"}.to_json)
      workflow = workflows["additionalProperties"].as_h
      workflow["additionalProperties"] = JSON::Any.new(false)
      workflow["required"] = string_array(["steps"])
      constrain_environment(workflow["properties"]["env"])
      secrets = workflow["properties"]["secrets"].as_h
      secrets["uniqueItems"] = JSON::Any.new(true)
      secrets["items"].as_h["pattern"] = JSON::Any.new(VARIABLE_NAME)
      matrix = workflow["properties"]["matrix"].as_h
      matrix["propertyNames"] = JSON.parse({pattern: "^[A-Za-z_][A-Za-z0-9_-]*$"}.to_json)
      matrix["additionalProperties"].as_h["minItems"] = JSON::Any.new(1_i64)
      matrix["additionalProperties"].as_h["uniqueItems"] = JSON::Any.new(true)
      inputs = workflow["properties"]["inputs"].as_h
      inputs["propertyNames"] = JSON.parse({pattern: "^[A-Za-z_][A-Za-z0-9_-]*$"}.to_json)
      input = inputs["additionalProperties"].as_h
      input["additionalProperties"] = JSON::Any.new(false)
      input.delete("required")
      constrain_cache(workflow["properties"]["cache"])
      steps = workflow["properties"]["steps"].as_h
      steps["minItems"] = JSON::Any.new(1_i64)
      step = steps["items"].as_h
      step["additionalProperties"] = JSON::Any.new(false)
      step["required"] = string_array(["run"])
      constrain_command(step["properties"]["run"])
      constrain_environment(step["properties"]["env"])
      step["properties"]["timeout"].as_h["minimum"] = JSON::Any.new(1_i64)
    end

    private def self.constrain_cache(schema : JSON::Any) : Nil
      # The field is optional, so the generator also allows null.
      cache = schema["anyOf"].as_a.find! { |option| option["properties"]? }.as_h
      cache["additionalProperties"] = JSON::Any.new(false)
      {"directories", "key"}.each do |name|
        paths = cache["properties"][name]
        constrain_patterns(paths, min_items: true)
        paths.as_h["uniqueItems"] = JSON::Any.new(true)
      end
    end

    private def self.constrain_environment(schema : JSON::Any) : Nil
      schema.as_h["propertyNames"] = JSON.parse({pattern: VARIABLE_NAME}.to_json)
    end

    private def self.constrain_command(schema : JSON::Any) : Nil
      command = schema.as_h
      command["minItems"] = JSON::Any.new(1_i64)
      command["prefixItems"] = JSON.parse([{type: "string", minLength: 1}].to_json)
      command["items"] = JSON.parse({type: "string"}.to_json)
    end

    private def self.constrain_patterns(schema : JSON::Any, min_items : Bool = false) : Nil
      object = schema.as_h
      object["minItems"] = JSON::Any.new(1_i64) if min_items
      object["items"].as_h["minLength"] = JSON::Any.new(1_i64)
    end

    private def self.string_array(values : Array(String)) : JSON::Any
      JSON::Any.new(values.map { |value| JSON::Any.new(value) })
    end
  end
end
