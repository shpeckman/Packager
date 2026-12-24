require "c/signal"
require "../error"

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
    SIGNALS = [Signal::INT, Signal::TERM, Signal::HUP, Signal::QUIT]

    # Returns the signal that caused the cancellation, or `nil` while active.
    getter signal : Signal?

    # Returns a channel that is closed on cancellation.
    getter channel : Channel(Nil) = Channel(Nil).new

    # Cancels on the first SIGINT, SIGTERM, SIGHUP or SIGQUIT received during the block.
    #
    # Signals that the caller of the program ignores, as `nohup` does, stay
    # ignored. The previous signal handling is restored afterwards.
    def self.trap(& : Cancellation -> T) : T forall T
      cancellation = new
      signals = SIGNALS.reject { |signal| ignored?(signal) }
      pipe_ignored = ignored?(Signal::PIPE)
      signals.each { |signal| signal.trap { cancellation.cancel(signal) } }
      # Unlike an ignored signal, a trapped one has its default effect in the steps.
      Signal::PIPE.trap { }
      begin
        survive_broken_pipes { yield cancellation }
      ensure
        signals.each(&.reset)
        pipe_ignored ? Signal::PIPE.ignore : Signal::PIPE.reset
      end
    end

    # Makes writing to a closed standard stream raise during the block. Newer
    # Crystal versions end the program there, before it has cleaned up.
    private def self.survive_broken_pipes(&)
      {% if IO::FileDescriptor.has_method?(:exit_on_broken_pipe=) %}
        streams = [STDOUT, STDERR]
        previous = streams.map(&.exit_on_broken_pipe?)
        streams.each(&.exit_on_broken_pipe = false)
        begin
          yield
        ensure
          streams.each_with_index { |stream, index| stream.exit_on_broken_pipe = previous[index] }
        end
      {% else %}
        yield
      {% end %}
    end

    private def self.ignored?(signal : Signal) : Bool
      action = LibC::Sigaction.new
      return false unless LibC.sigaction(signal.value, nil, pointerof(action)) == 0
      # SIG_IGN is the address 1.
      action.sa_sigaction.pointer.address == 1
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
