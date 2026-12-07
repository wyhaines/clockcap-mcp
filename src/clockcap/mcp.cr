require "./local_socket"

module ClockCap
  VERSION = "0.1.0"

  class MCP
    MODERN_VERSION  = "2026-07-28"
    LEGACY_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    VERSIONS        = [MODERN_VERSION] + LEGACY_VERSIONS
    SERVER_INFO     = {name: "clockcap-mcp", version: VERSION}
    CAPABILITIES    = {tools: {listChanged: false}}
    VERSION_KEY     = "io.modelcontextprotocol/protocolVersion"
    SERVER_KEY      = "io.modelcontextprotocol/serverInfo"

    @initialized = false

    def initialize(@writer : SocketClient)
    end

    def serve(input : IO, output : IO) : Nil
      while line = ClockCap.read_line(input, MAX_REQUEST_BYTES)
        if reply = receive(line)
          output.puts(reply)
          output.flush
        end
      end
    rescue ex : Error
      output.puts(error(nil, -32700, ex.to_s))
      output.flush
    end

    private def receive(line : String) : String?
      message = JSON.parse(line).as_h?
      id = message.try(&.["id"]?)
      method = message.try(&.["method"]?).try(&.as_s?)
      unless message && method && message["jsonrpc"]?.try(&.as_s?) == "2.0"
        return error(nil, -32600, "Invalid JSON-RPC request")
      end
      return unless id
      unless id.raw.is_a?(String | Int64 | Float64)
        return error(nil, -32600, "Invalid JSON-RPC request ID")
      end

      params = message["params"]? || JSON::Any.new({} of String => JSON::Any)
      return error(id, -32602, "Expected an object for params") unless arguments = params.as_h?

      dispatch(id, method, arguments)
    rescue JSON::ParseException
      error(nil, -32700, "Invalid JSON")
    end

    private def dispatch(id : JSON::Any, method : String, params : Hash(String, JSON::Any)) : String
      metadata = params["_meta"]?.try(&.as_h?)
      version = metadata.try(&.[VERSION_KEY]?).try(&.as_s?)
      if version == MODERN_VERSION
        return dispatch_modern(id, method, params)
      elsif version
        return error(id, -32022, "Unsupported protocol version", {supported: VERSIONS, requested: version})
      elsif method == "server/discover"
        return error(id, -32602, "Missing protocol version in params._meta")
      end

      case method
      when "initialize"
        requested = params["protocolVersion"]?.try(&.as_s?)
        return error(id, -32602, "Expected a protocolVersion string") unless requested
        version = LEGACY_VERSIONS.includes?(requested) ? requested : LEGACY_VERSIONS.first
        @initialized = true
        success(id, {protocolVersion: version, capabilities: CAPABILITIES, serverInfo: SERVER_INFO})
      when "ping"
        success(id, {} of String => String)
      else
        return error(id, -32002, "MCP session is not initialized") unless @initialized
        dispatch_tool(id, method, params, modern: false)
      end
    end

    private def dispatch_modern(id : JSON::Any, method : String, params : Hash(String, JSON::Any)) : String
      if method == "server/discover"
        success(id, {supportedVersions: VERSIONS, capabilities: CAPABILITIES}, modern: true)
      else
        dispatch_tool(id, method, params, modern: true)
      end
    end

    private def dispatch_tool(id : JSON::Any, method : String, params : Hash(String, JSON::Any), *, modern : Bool) : String
      case method
      when "tools/list"
        success(id, {tools: TOOLS}, modern: modern)
      when "tools/call"
        name = params["name"]?.try(&.as_s?)
        unless name && TOOLS.any? { |tool| tool.name == name }
          return error(id, -32602, "Unknown or missing tool name")
        end
        arguments = if value = params["arguments"]?
                      value.as_h?
                    else
                      {} of String => JSON::Any
                    end
        return error(id, -32602, "Expected an object for tool arguments") unless arguments

        call_tool(id, name, arguments, modern: modern)
      else
        error(id, -32601, "Method not found")
      end
    end

    private def call_tool(id : JSON::Any, name : String, arguments : Hash(String, JSON::Any), *, modern : Bool) : String
      data = @writer.call(name, arguments)
      success(id, {content: [{type: "text", text: data.to_pretty_json}], structuredContent: data}, modern: modern)
    rescue ex : Error
      success(id, {content: [{type: "text", text: ex.to_s}], isError: true}, modern: modern)
    end

    private def success(id : JSON::Any, fields, *, modern : Bool = false) : String
      JSON.build do |json|
        json.object do
          json.field "jsonrpc", "2.0"
          json.field "id", id
          json.field "result" do
            json.object do
              fields.each { |key, value| json.field key.to_s, value }
              if modern
                json.field "resultType", "complete"
                json.field "_meta", {SERVER_KEY => SERVER_INFO}
              end
            end
          end
        end
      end
    end

    private def error(id : JSON::Any?, code : Int32, message : String, data = nil) : String
      details = data ? {code: code, message: message, data: data} : {code: code, message: message}
      {jsonrpc: "2.0", id: id, error: details}.to_json
    end
  end
end
