module Packager
  # :nodoc:
  #
  # A process with everything it has started, for stopping all of it.
  #
  # Members stay known after their parent has ended, which is when the system
  # moves them to another parent. The start time tells a member from a later
  # process with the same number.
  class ProcessTree
    # Time between two looks at the process table.
    INTERVAL = 50.milliseconds

    # Time to wait for processes that were killed.
    KILL_PATIENCE = 1.second

    record Entry, pid : Int64, parent : Int64, group : Int64, start : String

    # The fields of `/proc/PID/stat` after the program name, which may itself
    # contain spaces and parentheses.
    protected def self.fields(pid : Int64 | String) : Array(String)?
      stat = File.read("/proc/#{pid}/stat")
      stat[(stat.rindex!(')') + 2)..].split(' ')
    rescue IO::Error
      nil
    end

    protected def self.entries : Hash(Int64, Entry)
      entries = {} of Int64 => Entry
      Dir.each_child("/proc") do |name|
        next unless pid = name.to_i64?
        next unless values = fields(pid)
        # Zombies have ended already.
        next if values[0].in?("Z", "X")
        entries[pid] = Entry.new(pid, values[1].to_i64, values[2].to_i64, values[19])
      end
      entries
    end

    # Returns whether the terminal sends its signals to Packager, and with it
    # to every process in the same group.
    def self.foreground? : Bool
      return false unless values = fields("self")
      values[2] == values[5]
    end

    @root : Int64

    # With *grouped*, all processes in the group that *root* leads belong to it.
    def initialize(root : Int, @grouped : Bool)
      @root = root.to_i64
      # Process number to start time, parents before their children.
      @members = {} of Int64 => String
      @signalled = Set(Int64).new
      if start = ProcessTree.fields(@root).try(&.[19])
        @members[@root] = start
      end
      refresh
    end

    # Sends *signal* to all members, gives them *grace* to end and kills the rest.
    #
    # Waits for *delay* first, in case they are ending by themselves.
    def stop(signal : Signal, grace : Time::Span, delay : Time::Span = Time::Span.zero) : Nil
      return if ended_within?(delay) { }
      return if ended_within?(grace) { @members.each_key { |pid| kill(pid, signal) if @signalled.add?(pid) } }
      ended_within?(KILL_PATIENCE) { @members.each_key { |pid| kill(pid, Signal::KILL) } }
    end

    # Yields before each wait, so that the block also sees new members.
    private def ended_within?(limit : Time::Span, & : ->) : Bool
      (limit / INTERVAL).ceil.to_i.times do
        refresh
        return true if @members.empty?
        yield
        sleep(INTERVAL)
      end
      refresh
      @members.empty?
    end

    private def refresh : Nil
      entries = ProcessTree.entries
      @members.select! { |pid, start| entries[pid]?.try(&.start) == start }
      loop do
        added = entries.each_value.select do |entry|
          next false if @members.has_key?(entry.pid)
          @members.has_key?(entry.parent) || (@grouped && entry.group == @root)
        end.to_a
        break if added.empty?
        added.each { |entry| @members[entry.pid] = entry.start }
      end
    end

    private def kill(pid : Int64, signal : Signal) : Nil
      LibC.kill(LibC::PidT.new(pid), signal.value)
    end
  end
end
