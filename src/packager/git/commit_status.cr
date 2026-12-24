require "../system/command"
require "../error"
require "./repository"

module Packager
  # The status that a workflow gives a commit on GitHub, set with the `gh` command.
  class CommitStatus
    # Raised when setting a status failed but may work later, for example
    # because GitHub does not have the commit yet.
    class Unavailable < Error
    end

    enum State
      Pending
      Success
      Failure
      Error
    end

    # How long `#post_when_available` keeps trying.
    PATIENCE      = 10.minutes
    MAXIMUM_DELAY = 15.seconds

    # How long `#track` keeps trying to replace the pending status.
    FINAL_PATIENCE = 10.seconds

    # The time that one call of `gh` may take.
    CALL_LIMIT = 30.seconds

    def initialize(@repository : Repository, @commit : String, @workflow : String)
    end

    # Returns *elapsed* in minutes and seconds.
    def self.duration(elapsed : Time::Span) : String
      minutes, seconds = elapsed.total_seconds.round.to_i64.divmod(60)
      minutes == 0 ? "#{seconds}s" : "#{minutes}m #{seconds}s"
    end

    # Sets the status; *description* is public to everyone who can read the repository.
    #
    # Raises `Unavailable` when a later attempt may succeed, otherwise `Error`.
    def post(state : State, description : String) : Nil
      result = Command.run("gh", [
        "api", "--hostname", @repository.host, "--method", "POST", "--silent",
        "repos/#{@repository}/statuses/#{@commit}",
        "-f", "state=#{state.to_s.downcase}",
        "-f", "context=packager/#{@workflow}",
        "-f", "description=#{description}",
      ], limit: CALL_LIMIT)
      return if result.status.success?
      message = failure(result.output.strip.presence || "gh failed")
      # gh exits with 4 when it is not logged in.
      denied = result.status.normal_exit? && result.status.exit_code == 4
      denied ||= result.output.matches?(/\(HTTP 40[134]\)/)
      raise denied ? Packager::Error.new(message) : Unavailable.new(message)
    rescue ex : Command::TimedOut
      raise Unavailable.new(failure(ex.message))
    end

    # Sets the status as soon as GitHub has the commit.
    #
    # Raises `Unavailable` when that takes longer than *patience*.
    def post_when_available(state : State, description : String, patience : Time::Span = PATIENCE, delay : Time::Span = 1.second) : Nil
      waited = Time::Span.zero
      loop do
        unavailable : Unavailable? = nil
        waited += Time.measure do
          post(state, description)
        rescue ex : Unavailable
          unavailable = ex
        end
        return unless error = unavailable
        raise error if waited >= patience
        sleep(delay)
        waited += delay
        delay = {delay * 2, MAXIMUM_DELAY}.min
      end
    end

    # Marks the commit as pending during the block and with its result afterwards.
    #
    # An exception from the block is raised again; a status that cannot be set
    # for it is reported to *stderr*.
    def track(stderr : IO, & : ->) : Nil
      post(State::Pending, "Running")
      failure : Exception? = nil
      elapsed = Time.measure do
        yield
      rescue ex
        failure = ex
      end
      unless error = failure
        finish(State::Success, "Passed in #{CommitStatus.duration(elapsed)}")
        return
      end
      begin
        case error
        when Interrupted     then finish(State::Error, "Interrupted")
        when Packager::Error then finish(State::Failure, "Failed after #{CommitStatus.duration(elapsed)}")
        else                      finish(State::Error, "Could not run")
        end
      rescue ex : Packager::Error
        stderr.puts("packager: #{ex.message}")
      end
      raise error
    end

    # A commit must not stay pending because one call failed.
    private def finish(state : State, description : String) : Nil
      post_when_available(state, description, FINAL_PATIENCE)
    end

    private def failure(reason : String?) : String
      "could not set the status of #{@commit[0, 12]} on #{@repository}: #{reason}"
    end
  end
end
