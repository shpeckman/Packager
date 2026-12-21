require "./packager/api"

exit Packager::CLI.new(ARGV).run
