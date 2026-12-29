require "repoutil"

# The command line over RepoUtil, whose types are also available under this name.
module Packager
  include RepoUtil
end

RepoUtil.program_name = "packager"

require "./version"
require "./cli/prompt"
require "./cli/default_selection"
require "./cli/interactive_init"
require "./cli/skill"
require "./cli/cli"
