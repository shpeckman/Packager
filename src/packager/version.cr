module Packager
  {% begin %}
    {% version_line = read_file("shard.yml").lines.find { |line| line.starts_with?("version:") } %}
    VERSION = {{ version_line.split(":")[1].strip }}
  {% end %}
end
