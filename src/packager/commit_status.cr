require "./command"
require "./error"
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
      ])
      return if result.status.success?
      message = "could not set the status of #{@commit[0, 12]} on #{@repository}: #{result.output.strip.presence || "gh failed"}"
      # gh exits with 4 when it is not logged in.
      denied = result.status.normal_exit? && result.status.exit_code == 4
      denied ||= result.output.matches?(/\(HTTP 40[134]\)/)
      raise denied ? Packager::Error.new(message) : Unavailable.new(message)
    end

    # Sets the status as soon as GitHub has the commit.
    #
    # Raises `Unavailable` when that takes longer than *patience*.
    def post_when_available(state : State, description : String, patience : Time::Span = PATIENCE, delay : Time::Span = 1.second) : Nil
      waited = Time::Span.zero
      loop do
        begin
          return post(state, description)
        rescue ex : Unavailable
          raise ex if waited >= patience
        end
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
        post(State::Success, "Passed in #{CommitStatus.duration(elapsed)}")
        return
      end
      begin
        case error
        when Interrupted     then post(State::Error, "Interrupted")
        when Packager::Error then post(State::Failure, "Failed after #{CommitStatus.duration(elapsed)}")
        else                      post(State::Error, "Could not run")
        end
      rescue ex : Packager::Error
        stderr.puts("packager: #{ex.message}")
      end
      raise error
    end
  end
end
