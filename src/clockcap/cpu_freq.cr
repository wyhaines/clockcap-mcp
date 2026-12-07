require "json"

module ClockCap
  class Error < Exception
  end

  record Cap, policy_id : Int32, cpus : Array(Int32), max_khz : Int64 do
    include JSON::Serializable
  end

  record Policy, cap : Cap, min_khz : Int64, hardware_max_khz : Int64 do
    def to_json(json : JSON::Builder) : Nil
      {
        policy_id:        cap.policy_id,
        cpus:             cap.cpus,
        max_khz:          cap.max_khz,
        min_khz:          min_khz,
        hardware_max_khz: hardware_max_khz,
      }.to_json(json)
    end
  end

  class CPUFreq
    def initialize(@root : String)
    end

    def policies : Array(Policy)
      policies = Dir.glob(File.join(@root, "policy*")).compact_map do |path|
        next unless match = /\Apolicy(\d+)\z/.match(File.basename(path))
        policy_id = match[1].to_i
        cpus = File.read(File.join(path, "related_cpus")).split.map(&.to_i).sort!
        raise Error.new("Policy #{policy_id} has no related CPUs") if cpus.empty?

        cap = Cap.new(policy_id, cpus, read_khz(policy_id, "scaling_max_freq"))
        Policy.new(cap, read_khz(policy_id, "scaling_min_freq"), read_khz(policy_id, "cpuinfo_max_freq"))
      end
      raise Error.new("No CPUFreq policies found in #{@root}") if policies.empty?

      policies.sort_by!(&.cap.policy_id)
    rescue ex : ArgumentError | IO::Error
      raise Error.new("Cannot read CPUFreq policies: #{ex.message}")
    end

    def set_cap(cpu : Int32, max_khz : Int64) : Policy
      policy = policies.find(&.cap.cpus.includes?(cpu))
      raise Error.new("CPU #{cpu} has no CPUFreq policy") unless policy

      apply([{policy, max_khz}]).first
    end

    def apply_profile(caps : Array(Cap)) : Array(Policy)
      current = policies
      saved = caps.sort_by(&.policy_id)
      expected = saved.map { |cap| {cap.policy_id, cap.cpus} }
      actual = current.map { |policy| {policy.cap.policy_id, policy.cap.cpus} }
      raise Error.new("Profile CPUFreq policies do not match the current CPU topology") unless expected == actual

      apply(current.zip(saved.map(&.max_khz)))
    end

    private def apply(changes : Array(Tuple(Policy, Int64))) : Array(Policy)
      changes.each do |policy, max_khz|
        unless max_khz.in?(policy.min_khz..policy.hardware_max_khz)
          raise Error.new("Policy #{policy.cap.policy_id} accepts caps from #{policy.min_khz} to #{policy.hardware_max_khz} kHz")
        end
      end

      attempted = [] of Cap
      begin
        changes.map do |policy, max_khz|
          old = policy.cap
          if max_khz != old.max_khz
            attempted << old
            write_verified(old.policy_id, max_khz)
          end
          updated = Cap.new(old.policy_id, old.cpus, max_khz)
          Policy.new(updated, policy.min_khz, policy.hardware_max_khz)
        end
      rescue ex : Error | IO::Error
        failures = restore(attempted)
        detail = if failures.empty?
                   "Previous caps restored"
                 else
                   "Could not restore #{failures.join("; ")}"
                 end
        raise Error.new("Cannot apply CPU caps: #{ex.message}. #{detail}")
      end
    end

    private def restore(attempted : Array(Cap)) : Array(String)
      attempted.reverse.compact_map do |cap|
        if read_khz(cap.policy_id, "scaling_max_freq") != cap.max_khz
          write_verified(cap.policy_id, cap.max_khz)
        end
        nil
      rescue ex : Error | IO::Error
        "policy #{cap.policy_id}: #{ex.message}"
      end
    end

    private def write_verified(policy_id : Int32, max_khz : Int64)
      write_cap(policy_id, max_khz)
      actual = read_khz(policy_id, "scaling_max_freq")
      if actual != max_khz
        raise Error.new("Policy #{policy_id} reports #{actual} kHz after requesting #{max_khz} kHz")
      end
    end

    protected def write_cap(policy_id : Int32, max_khz : Int64)
      File.write(attribute(policy_id, "scaling_max_freq"), "#{max_khz}\n")
    end

    private def read_khz(policy_id : Int32, name : String) : Int64
      value = File.read(attribute(policy_id, name)).strip.to_i64?
      raise Error.new("Policy #{policy_id} has an invalid #{name}") unless value && value > 0
      value
    end

    private def attribute(policy_id : Int32, name : String) : String
      File.join(@root, "policy#{policy_id}", name)
    end
  end
end
