module Packager
  # Supplies interactive answers for project initialization.
  module Prompter
    abstract def ask(label : String, value : String = "", placeholder : String = "") : String
    abstract def choose(label : String, options : Array(String), selected : Array(String)) : Array(String)
    abstract def confirm(label : String, default : Bool = false) : Bool
  end

  # Uses the external gum terminal UI as a prompt provider.
  class Gum
    include Prompter

    def self.ensure_available! : Nil
      unless Process.find_executable("gum")
        raise Error.new("gum is required for --interactive; install gum or omit the flag")
      end
      unless STDIN.tty? && STDERR.tty?
        raise Error.new("--interactive requires a terminal")
      end
    end

    def ask(label : String, value : String = "", placeholder : String = "") : String
      args = ["input", "--prompt", "#{label}: ", "--value", value]
      args.concat(["--placeholder", placeholder]) unless placeholder.empty?
      result = run_gum(args)
      ensure_success!(result)
      result.output.strip
    end

    def choose(label : String, options : Array(String), selected : Array(String)) : Array(String)
      args = ["choose", "--no-limit", "--ordered", "--header", label]
      args.concat(["--selected", selected.join(',')]) unless selected.empty?
      args.concat(options)
      result = run_gum(args)
      ensure_success!(result)
      result.output.lines.map(&.strip).reject(&.empty?)
    end

    def confirm(label : String, default : Bool = false) : Bool
      result = run_gum(["confirm", label, "--default=#{default}"])
      case result.status.exit_code
      when 0
        true
      when 1
        false
      else
        raise Error.new("interactive prompt cancelled")
      end
    end

    private def run_gum(args : Array(String)) : Command::Result
      output = IO::Memory.new
      status = Process.run("gum", args, input: STDIN, output: output, error: STDERR)
      Command::Result.new(output.to_s, status)
    rescue ex : IO::Error
      raise Error.new("could not run gum: #{ex.message}")
    end

    private def ensure_success!(result : Command::Result) : Nil
      unless result.status.success?
        raise Error.new("interactive prompt cancelled")
      end
    end
  end
end
