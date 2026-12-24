require "./error"

module Packager
  # Raised when a signal stops a run.
  class Interrupted < Error
    getter signal : Signal

    def initialize(@signal : Signal)
      super("interrupted by SIG#{signal}")
    end

    # Returns the conventional shell exit status for the signal.
    def exit_status : Int32
      128 + signal.value
    end
  end

  # Tells running steps to stop.
  class Cancellation
    SIGNALS = [Signal::INT, Signal::TERM, Signal::HUP]

    # Returns the signal that caused the cancellation, or `nil` while active.
    getter signal : Signal?

    # Returns a channel that is closed on cancellation.
    getter channel : Channel(Nil) = Channel(Nil).new

    # Cancels on the first SIGINT, SIGTERM or SIGHUP received during the block.
    #
    # The default signal handling is restored afterwards.
    def self.trap(& : Cancellation -> T) : T forall T
      cancellation = new
      SIGNALS.each { |signal| signal.trap { cancellation.cancel(signal) } }
      begin
        yield cancellation
      ensure
        SIGNALS.each(&.reset)
      end
    end

    # Requests the stop; later calls have no effect.
    def cancel(signal : Signal) : Nil
      return if @signal
      @signal = signal
      @channel.close
    end

    # Raises `Interrupted` after a cancellation.
    def check! : Nil
      @signal.try { |signal| raise Interrupted.new(signal) }
    end
  end
end
