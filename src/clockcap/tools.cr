require "./profiles"

module ClockCap
  record Parameter, name : String, type : String, description : String, minimum : Int32? = nil,
    maximum : Int32? = nil do
    def to_json(json : JSON::Builder) : Nil
      json.object do
        json.field "type", type
        json.field "description", description
        json.field "minimum", minimum if minimum
        json.field "maximum", maximum if maximum
      end
    end

    def valid?(value : JSON::Any) : Bool
      return !value.as_s?.nil? if type == "string"
      return false unless number = value.as_i64?
      number.in?((minimum || Int32::MIN)..(maximum || Int64::MAX))
    end
  end

  record Tool, name : String, description : String, read_only : Bool,
    destructive : Bool = false, parameters : Array(Parameter) = [] of Parameter do
    def to_json(json : JSON::Builder) : Nil
      {
        name:        name,
        description: description,
        inputSchema: {
          type:                 "object",
          properties:           parameters.to_h { |parameter| {parameter.name, parameter} },
          required:             parameters.map(&.name),
          additionalProperties: false,
        },
        annotations: {readOnlyHint: read_only, destructiveHint: destructive, openWorldHint: false},
      }.to_json(json)
    end

    def validate(arguments : Hash(String, JSON::Any)) : Nil
      extra = arguments.keys - parameters.map(&.name)
      raise Error.new("Unknown argument(s): #{extra.join(", ")}") unless extra.empty?

      parameters.each do |parameter|
        value = arguments[parameter.name]?
        unless value && parameter.valid?(value)
          raise Error.new("Invalid or missing #{parameter.name}: #{parameter.description}")
        end
      end
    end
  end

  PROFILE_NAME = Parameter.new("name", "string", "Profile name (letters, digits, underscores or hyphens)")
  CPU_ID       = Parameter.new("cpu", "integer", "Logical CPU number", minimum: 0, maximum: Int32::MAX)
  MAX_KHZ      = Parameter.new("max_khz", "integer", "Maximum frequency in kHz (3000000 is 3 GHz)", minimum: 1)

  TOOLS = [
    Tool.new("list_clock_caps", "Read live maximum frequencies, limits and CPU membership for each CPUFreq policy.", true),
    Tool.new("list_profiles", "List saved cap profile names.", true),
    Tool.new("show_profile", "Read the CPUFreq policies and caps saved in a profile.", true, parameters: [PROFILE_NAME]),
    Tool.new("apply_profile", "Apply all caps in a saved profile to the current CPUs.", false, destructive: true, parameters: [PROFILE_NAME]),
    Tool.new("set_cpu_cap", "Set the cap for a logical CPU's policy. Every CPU sharing that policy gets the same cap.", false, destructive: true, parameters: [CPU_ID, MAX_KHZ]),
    Tool.new("save_profile", "Save the current caps under a new name. Fails if the name exists.", false, parameters: [PROFILE_NAME]),
    Tool.new("replace_profile", "Overwrite an existing profile with the current caps. Requires an existing name.", false, destructive: true, parameters: [PROFILE_NAME]),
    Tool.new("delete_profile", "Delete a saved profile. The live caps stay as they are.", false, destructive: true, parameters: [PROFILE_NAME]),
  ]

  class Controller
    @lock = Mutex.new

    def initialize(@cpu_freq : CPUFreq, @profiles : Profiles)
    end

    def call(name : String, arguments : Hash(String, JSON::Any))
      tool = TOOLS.find { |candidate| candidate.name == name }
      raise Error.new("Unknown tool: #{name}") unless tool
      tool.validate(arguments)

      @lock.synchronize do
        case name
        when "list_clock_caps"
          {policies: @cpu_freq.policies}
        when "list_profiles"
          {profiles: @profiles.names}
        when "show_profile"
          @profiles.read(arguments["name"].as_s)
        when "apply_profile"
          profile = @profiles.read(arguments["name"].as_s)
          {profile: profile.name, policies: @cpu_freq.apply_profile(profile.caps)}
        when "set_cpu_cap"
          @cpu_freq.set_cap(arguments["cpu"].as_i, arguments["max_khz"].as_i64)
        when "save_profile", "replace_profile"
          profile = Profile.new(arguments["name"].as_s, @cpu_freq.policies.map(&.cap))
          @profiles.save(profile, replace: name == "replace_profile")
        when "delete_profile"
          profile_name = arguments["name"].as_s
          @profiles.delete(profile_name)
          {deleted: profile_name}
        else
          raise Error.new("Unknown tool: #{name}")
        end
      end
    end
  end
end
