require "json-schema"

# Builds and validates the JSON Schema representation of `Manifest`.
module Packager::ManifestSchema
  DIALECT = "https://json-schema.org/draft/2020-12/schema"

  # Returns the draft 2020-12 schema for `packager.json`.
  def self.document : JSON::Any
    schema = JSON.parse(Manifest.json_schema.to_json)
    refuse_null_defaults(schema, Manifest)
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
    mapping = dependencies["properties"].as_h["files"].as_h["items"].as_h
    mapping["additionalProperties"] = JSON::Any.new(false)

    actions = properties["actions"].as_h
    actions["additionalProperties"] = JSON::Any.new(false)
    actions["properties"].as_h.each_value do |commands|
      constrain_command(commands.as_h["items"])
    end

    package = properties["package"].as_h
    package["additionalProperties"] = JSON::Any.new(false)
    constrain_secrets(package["properties"]["secrets"])

    constrain_workflows(properties["workflows"])
    constrain_pushes(properties["pushes"])
    properties["needs"].as_h["uniqueItems"] = JSON::Any.new(true)
    workspace = value_option(properties["workspace"]).as_h
    workspace["additionalProperties"] = JSON::Any.new(false)
    workspace["required"] = string_array(["members"])
    constrain_patterns(workspace["properties"]["members"], min_items: true)

    installer = properties["installer"].as_h
    installer["additionalProperties"] = JSON::Any.new(false)
    schema
  end

  # Returns all schema violations in *document*. Leaves the form of `repository`
  # to `Manifest#validate!`.
  def self.validate(document : JSON::Any) : Array(JSON::Schema::Error)
    schema = document()
    # `ReleaseHost.parse` names the accepted forms, a violated pattern only quotes itself.
    value_option(schema["properties"]["repository"]).as_h.delete("pattern")
    JSON::Schema::Validator.new(schema).validate(document)
  end

  # The generator lets every property with a default value be null, as `from_json` does.
  # A manifest may only use null where the type is nilable; anywhere else it is a mistake,
  # and the plain schema gives a more precise error than an `anyOf`.
  private def self.refuse_null_defaults(schema : JSON::Any, type : T.class) : Nil forall T
    {% if T <= Array %}
        refuse_null_defaults(schema["items"], {{T.type_vars[0]}})
      {% elsif T <= Hash %}
        refuse_null_defaults(schema["additionalProperties"], {{T.type_vars[1]}})
      {% elsif T.ancestors.includes?(JSON::Serializable) %}
        properties = schema["properties"].as_h
        {% for ivar in T.instance_vars %}
          {% field = ivar.annotation(JSON::Field) %}
          {% unless field && (field[:ignore] || field[:ignore_deserialize]) %}
            {% key = ((field && field[:key]) || ivar).id.stringify %}
            {% if ivar.type.nilable? %}
              {% members = ivar.type.union_types.reject { |member| member == Nil } %}
              {% if members.size == 1 %}
                refuse_null_defaults(value_option(properties[{{key}}]), {{members[0]}})
              {% end %}
            {% else %}
              {% if ivar.has_default_value? %}
                properties[{{key}}] = without_null(properties[{{key}}])
              {% end %}
              refuse_null_defaults(properties[{{key}}], {{ivar.type}})
            {% end %}
          {% end %}
        {% end %}
      {% end %}
  end

  # Returns the option of a nullable *schema* that describes its value.
  private def self.value_option(schema : JSON::Any) : JSON::Any
    schema["anyOf"].as_a.find! { |option| option["type"]? != "null" }
  end

  private def self.without_null(schema : JSON::Any) : JSON::Any
    plain = value_option(schema).as_h
    schema.as_h.each { |keyword, value| plain[keyword] = value unless keyword == "anyOf" }
    JSON::Any.new(plain)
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
    constrain_patterns(rule["properties"]["paths"], min_items: true)
    rule["properties"]["paths"].as_h["uniqueItems"] = JSON::Any.new(true)
  end

  private def self.constrain_workflows(schema : JSON::Any) : Nil
    workflows = schema.as_h
    workflows["propertyNames"] = JSON.parse({pattern: "^[A-Za-z0-9][A-Za-z0-9._-]*$"}.to_json)
    workflow = workflows["additionalProperties"].as_h
    workflow["additionalProperties"] = JSON::Any.new(false)
    workflow["required"] = string_array(["steps"])
    constrain_environment(workflow["properties"]["env"])
    constrain_secrets(workflow["properties"]["secrets"])
    matrix = workflow["properties"]["matrix"].as_h
    matrix["propertyNames"] = JSON.parse({pattern: "^[A-Za-z_][A-Za-z0-9_-]*$"}.to_json)
    matrix["additionalProperties"].as_h["minItems"] = JSON::Any.new(1_i64)
    matrix["additionalProperties"].as_h["uniqueItems"] = JSON::Any.new(true)
    inputs = workflow["properties"]["inputs"].as_h
    inputs["propertyNames"] = JSON.parse({pattern: "^[A-Za-z_][A-Za-z0-9_-]*$"}.to_json)
    input = inputs["additionalProperties"].as_h
    input["additionalProperties"] = JSON::Any.new(false)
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

  private def self.constrain_secrets(schema : JSON::Any) : Nil
    secrets = schema.as_h
    secrets["uniqueItems"] = JSON::Any.new(true)
    secrets["items"].as_h["pattern"] = JSON::Any.new(VARIABLE_NAME)
  end

  private def self.constrain_cache(schema : JSON::Any) : Nil
    cache = value_option(schema).as_h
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
