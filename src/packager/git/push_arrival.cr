require "../error"
require "../system/command"
require "./git"

module Packager
  # Waits for a push to reach the remote. Git has no hook that runs after a push.
  # :nodoc:
  module PushArrival
    PATIENCE      = 10.minutes
    MAXIMUM_DELAY = 15.seconds
    CALL_LIMIT    = 30.seconds

    # Returns once *ref* is *id* on the remote at *url*, and raises `Error`
    # when that takes longer than *patience*.
    def self.wait(root : String, url : String, ref : String, id : String, cancellation : Cancellation? = nil,
                  patience : Time::Span = PATIENCE, delay : Time::Span = 1.second) : Nil
      waited = Time::Span.zero
      until arrived?(root, url, ref, id, cancellation)
        raise Error.new("#{ref} did not reach the remote, so its workflows were not run") if waited >= patience
        sleep delay
        waited += delay
        delay = {delay * 2, MAXIMUM_DELAY}.min
      end
    end

    # A failed call counts as not arrived: the network may come back.
    private def self.arrived?(root, url, ref, id, cancellation) : Bool
      output = IO::Memory.new
      result = Command.run("git", ["ls-remote", "--", url, ref], chdir: root, env: Git.unattended_environment,
        stdout: output, limit: CALL_LIMIT, cancellation: cancellation)
      result.status.success? && output.to_s.each_line.any? { |line| line.split('\t') == [id, ref] }
    end
  end
end
