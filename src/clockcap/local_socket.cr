require "socket"
require "./tools"

module ClockCap
  MAX_REQUEST_BYTES = 64 * 1024
  MAX_REPLY_BYTES   = 2 * 1024 * 1024

  def self.read_line(io : IO, limit : Int32) : String?
    return unless line = io.gets(limit + 1)
    raise Error.new("Incomplete or oversized JSON message") if line.bytesize > limit || !line.ends_with?('\n')
    line
  end

  class SocketClient
    def initialize(@path : String)
    end

    def call(name : String, arguments : Hash(String, JSON::Any)) : JSON::Any
      UNIXSocket.open(@path) do |socket|
        socket.read_timeout = 15.seconds
        socket.write_timeout = 5.seconds
        socket.puts({name: name, arguments: arguments}.to_json)
        socket.flush
        line = ClockCap.read_line(socket, MAX_REPLY_BYTES)
        raise Error.new("ClockCap writer closed the connection without a reply") unless line

        reply = JSON.parse(line)
        if message = reply["error"]?.try(&.as_s?)
          raise Error.new(message)
        end
        reply["result"]
      end
    rescue ex : IO::Error
      raise Error.new("ClockCap writer at #{@path}: #{ex.message}")
    end
  end

  class Writer
    def initialize(@controller : Controller)
    end

    def serve(server : UNIXServer) : Nil
      while socket = server.accept?
        spawn handle(socket)
      end
    end

    private def handle(socket : UNIXSocket) : Nil
      socket.read_timeout = 5.seconds
      socket.write_timeout = 5.seconds
      socket.puts dispatch(socket)
      socket.flush
    rescue IO::Error
      # A disconnected client cannot receive its response.
    ensure
      socket.close
    end

    private def dispatch(socket : UNIXSocket) : String
      line = ClockCap.read_line(socket, MAX_REQUEST_BYTES)
      raise Error.new("Missing writer request") unless line

      request = JSON.parse(line).as_h?
      raise Error.new("Writer request must be an object") unless request
      name = request["name"]?.try(&.as_s?)
      arguments = request["arguments"]?.try(&.as_h?)
      raise Error.new("Writer request requires a name and arguments object") unless name && arguments

      {result: @controller.call(name, arguments)}.to_json
    rescue ex : Error | JSON::ParseException | IO::Error
      {error: ex.to_s}.to_json
    end
  end
end
