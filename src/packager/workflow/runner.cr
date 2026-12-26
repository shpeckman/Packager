require "../git/commit_status"
require "../git/remote_branches"
require "../system/cancellation"
require "../error"
require "./runner_state"

module Packager
  # Tests the new commits on branches of a git remote.
  #
  # Only the newest commit of a branch is tested, and only once, whether it
  # passes or fails.
  class Runner
    DEFAULT_INTERVAL = 1.minute
    MINIMUM_INTERVAL = 10.seconds

    # The longest pause after repeated problems, unless the interval is longer.
    MAXIMUM_DELAY = 5.minutes

    # Messages go to *log*. With *repository*, tested commits get the commit
    # status of *workflow* there.
    def initialize(
      @workflow : String,
      @remote : RemoteBranches,
      @branches : Array(String),
      @state : RunnerState,
      @log : IO = STDERR,
      @repository : Repository? = nil,
      @cancellation : Cancellation = Cancellation.new,
    )
      # The last problem of each branch, and of the remote under `nil`.
      @problems = {} of String? => String
    end

    # Yields every new commit, looking for them every *interval*, until cancelled.
    #
    # The block tests the commit and raises `Error` when it fails. Raises
    # `Interrupted` when cancelled.
    def watch(interval : Time::Span = DEFAULT_INTERVAL, & : String ->) : NoReturn
      delay = interval
      loop do
        complete = poll { |commit| yield commit }
        delay = complete ? interval : {delay * 2, {interval, MAXIMUM_DELAY}.max}.min
        pause(delay)
      end
    end

    # Yields the commits that are new since the last time and returns whether
    # all branches could be looked at.
    #
    # A commit whose test could not start is yielded again the next time, as
    # is one whose test was interrupted.
    def poll(& : String ->) : Bool
      begin
        tips = @remote.tips(@branches)
      rescue ex : Interrupted
        raise ex
      rescue ex : Error
        report(nil, ex.message)
        return false
      end
      @problems.delete(nil)
      complete = true
      @branches.each do |branch|
        @cancellation.check!
        begin
          if tip = tips[branch]?
            update(branch, tip) { |commit| yield commit }
            @problems.delete(branch)
          else
            report(branch, "the branch does not exist on #{@remote.remote}")
          end
        rescue ex : Interrupted
          raise ex
        rescue ex : Error | IO::Error
          report(branch, ex.message)
          complete = false
        end
      end
      complete
    end

    private def update(branch : String, tip : String, & : String ->) : Nil
      return if tested?(branch, tip)
      # The branch may have moved since it was listed.
      commit = @remote.fetch(branch)
      return if tested?(branch, commit)
      if run = @state.find(commit)
        log("#{commit[0, 12]} on #{branch} #{run.result.to_s.downcase} before")
      else
        run = test(branch, commit) { yield commit }
      end
      @state.record(branch, run)
    end

    private def tested?(branch : String, commit : String) : Bool
      @state.runs[branch]?.try(&.commit) == commit
    end

    # Raises only when the test could not start or was interrupted.
    private def test(branch : String, commit : String, & : ->) : RunnerState::Run
      log("running #{@workflow} for #{commit[0, 12]} on #{branch}")
      started = false
      result = RunnerState::Result::Failed
      elapsed = Time.measure do
        track(commit) do
          started = true
          yield
          result = RunnerState::Result::Passed
        end
      rescue ex : Interrupted
        raise ex
      rescue ex : Error | IO::Error
        raise ex unless started
        # Also a status that could not be set after the run.
        log(ex.message)
      end
      log("#{@workflow} #{result.to_s.downcase} for #{commit[0, 12]} in #{CommitStatus.duration(elapsed)}")
      RunnerState::Run.new(commit, result, Time.utc)
    end

    private def track(commit : String, & : ->) : Nil
      if repository = @repository
        CommitStatus.new(repository, commit, @workflow).track(@log) { yield }
      else
        yield
      end
    end

    private def pause(delay : Time::Span) : Nil
      select
      when @cancellation.channel.receive?
        @cancellation.check!
      when timeout(delay)
      end
    end

    # Logs a problem once, not at every poll.
    private def report(branch : String?, message : String?) : Nil
      message ||= "unknown error"
      return if @problems[branch]? == message
      @problems[branch] = message
      log(branch ? "#{branch}: #{message}" : message)
    end

    private def log(message : String?) : Nil
      @log.puts("packager: #{message}")
      @log.flush
    end
  end
end
