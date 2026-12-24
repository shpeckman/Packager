# Older versions do not let `**/` match zero directories in `File.match?`, so
# excluded files in the project root would be packaged.
{% if compare_versions(Crystal::VERSION, "1.16.0") < 0 %}
  {% raise "Packager needs Crystal 1.16 or newer" %}
{% end %}

module Packager
  # Applies project globs without interpreting literal root path characters.
  module Glob
    OPTIONS = File::MatchOptions.glob_default | File::MatchOptions::DotFiles

    def self.entries(root : String, pattern : String) : Array(String)
      Dir.glob(File.join(escape(root), pattern), match: OPTIONS)
    end

    private def self.escape(path : String) : String
      String.build do |escaped|
        path.each_char do |char|
          escaped << '\\' if "\\*?[]{}".includes?(char)
          escaped << char
        end
      end
    end
  end
end
