require "option_parser"
require "./clockcap/mcp"

module ClockCap
  DEFAULT_SOCKET  = "/run/clockcap-mcp.sock"
  DEFAULT_CPUFREQ = "/sys/devices/system/cpu/cpufreq"
  DEFAULT_STATE   = "/var/lib/clockcap-mcp"

  def self.run(args : Array(String)) : Nil
    mode = args.first?.in?({"serve", "daemon"}) ? args.shift : "serve"
    socket_path = DEFAULT_SOCKET
    cpufreq_root = DEFAULT_CPUFREQ
    state_directory = DEFAULT_STATE

    OptionParser.parse(args) do |parser|
      parser.banner = "Usage: clockcap-mcp [serve|daemon] [options]"
      parser.on("--socket PATH", "Unix socket path (default: #{DEFAULT_SOCKET})") { |value| socket_path = value }
      if mode == "daemon"
        parser.on("--cpufreq-root PATH", "CPUFreq policy directory") { |value| cpufreq_root = value }
        parser.on("--state-dir PATH", "Persistent state directory") { |value| state_directory = value }
      end
      parser.on("-v", "--version", "Print the version") { puts VERSION; exit }
      parser.on("-h", "--help", "Show usage") { puts parser; exit }
      parser.unknown_args do |remaining|
        raise Error.new("Unexpected arguments: #{remaining.join(" ")}") unless remaining.empty?
      end
    end

    if mode == "daemon"
      controller = Controller.new(CPUFreq.new(cpufreq_root), Profiles.new(File.join(state_directory, "profiles")))
      serve_writer(Writer.new(controller), socket_path)
    else
      MCP.new(SocketClient.new(socket_path)).serve(STDIN, STDOUT)
    end
  end

  private def self.serve_writer(writer : Writer, socket_path : String) : Nil
    if ENV["LISTEN_PID"]? == Process.pid.to_s && ENV["LISTEN_FDS"]? == "1"
      server = UNIXServer.new(fd: 3)
      begin
        writer.serve(server)
      ensure
        server.close(delete: false)
      end
    else
      raise Error.new("Socket path already exists: #{socket_path}") if File.info?(socket_path, follow_symlinks: false)
      UNIXServer.open(socket_path) do |server|
        File.chmod(socket_path, 0o600)
        writer.serve(server)
      end
    end
  end
end

begin
  ClockCap.run(ARGV)
rescue ex : ClockCap::Error | IO::Error | OptionParser::Exception
  STDERR.puts "clockcap-mcp: #{ex.message}"
  exit 1
end
