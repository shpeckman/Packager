require "random/secure"
require "./reporter"

module Packager
  # Groups the log of a GitLab CI job into collapsible sections.
  class GitLab < Reporter
    # Returns a reporter that writes its sections to *log*.
    def with_log(log : IO) : Reporter
      GitLab.new(log)
    end

    # Groups the log lines written by the block in a section named *title*.
    def group(title : String, & : ->) : Nil
      # Sections with the same name would be merged by GitLab.
      name = "packager_#{Random::Secure.hex(8)}"
      put_line("\e[0Ksection_start:#{Time.utc.to_unix}:#{name}\r\e[0K#{title.gsub(/[[:cntrl:]]/, ' ')}")
      begin
        yield
      ensure
        put_line("\e[0Ksection_end:#{Time.utc.to_unix}:#{name}\r\e[0K")
      end
    end
  end
end
