require "spec"
require "file_utils"
require "random/secure"
require "../src/clockcap/mcp"

module ClockCapSpec
  def self.with_cpu_freq(&)
    directory = File.join(Dir.tempdir, "clockcap-spec-#{Random::Secure.hex(8)}")
    Dir.mkdir(directory, 0o700)
    policy(directory, 0, "0 4", 3_000_000)
    policy(directory, 10, "10 11", 3_600_000)
    yield directory
  ensure
    FileUtils.rm_rf(directory) if directory
  end

  def self.policy(directory : String, id : Int32, cpus : String, max_khz : Int32) : Nil
    path = File.join(directory, "policy#{id}")
    Dir.mkdir(path)
    File.write(File.join(path, "related_cpus"), "#{cpus}\n")
    File.write(File.join(path, "cpuinfo_max_freq"), "5200000\n")
    File.write(File.join(path, "scaling_min_freq"), "400000\n")
    File.write(File.join(path, "scaling_max_freq"), "#{max_khz}\n")
  end

  def self.with_writer(&)
    with_cpu_freq do |directory|
      profiles = ClockCap::Profiles.new(File.join(directory, "profiles"))
      controller = ClockCap::Controller.new(ClockCap::CPUFreq.new(directory), profiles)
      path = File.join(directory, "writer.sock")
      UNIXServer.open(path) do |server|
        spawn ClockCap::Writer.new(controller).serve(server)
        yield path, directory
      end
    end
  end

  def self.call(client : ClockCap::SocketClient, tool : String, **arguments) : JSON::Any
    client.call(tool, JSON.parse(arguments.to_json).as_h)
  end

  def self.run_mcp(path : String, messages : String) : Array(JSON::Any)
    input = IO::Memory.new(messages)
    output = IO::Memory.new
    ClockCap::MCP.new(ClockCap::SocketClient.new(path)).serve(input, output)
    output.to_s.lines.map { |line| JSON.parse(line) }
  end

  class RoundingCPUFreq < ClockCap::CPUFreq
    protected def write_cap(policy_id : Int32, max_khz : Int64)
      actual = policy_id == 10 && max_khz == 2_800_000 ? 2_750_000_i64 : max_khz
      super(policy_id, actual)
    end
  end
end

describe ClockCap::Controller do
  it "lists caps, adjusts shared policies, and manages the complete profile lifecycle" do
    ClockCapSpec.with_writer do |path, directory|
      client = ClockCap::SocketClient.new(path)
      ClockCapSpec.call(client, "list_clock_caps")["policies"].as_a.map(&.["max_khz"].as_i).should eq([3_000_000, 3_600_000])
      ClockCapSpec.call(client, "save_profile", name: "baseline")["name"].as_s.should eq("baseline")
      ClockCapSpec.call(client, "list_profiles")["profiles"].as_a.map(&.as_s).should eq(["baseline"])

      updated = ClockCapSpec.call(client, "set_cpu_cap", cpu: 4, max_khz: 2_500_000)
      updated["policy_id"].as_i.should eq(0)
      updated["cpus"].as_a.map(&.as_i).should eq([0, 4])
      File.read(File.join(directory, "policy0/scaling_max_freq")).strip.should eq("2500000")
      File.read(File.join(directory, "policy10/scaling_max_freq")).strip.should eq("3600000")

      saved = ClockCapSpec.call(client, "show_profile", name: "baseline")
      saved["caps"][0]["max_khz"].as_i.should eq(3_000_000)
      ClockCapSpec.call(client, "apply_profile", name: "baseline")["policies"][0]["max_khz"].as_i.should eq(3_000_000)

      ClockCapSpec.call(client, "set_cpu_cap", cpu: 11, max_khz: 3_200_000)
      ClockCapSpec.call(client, "replace_profile", name: "baseline")["caps"][1]["max_khz"].as_i.should eq(3_200_000)
      profiles = ClockCap::Profiles.new(File.join(directory, "profiles"))
      profiles.read("baseline").caps.last.max_khz.should eq(3_200_000)
      ClockCapSpec.call(client, "delete_profile", name: "baseline")["deleted"].as_s.should eq("baseline")
      ClockCapSpec.call(client, "list_profiles")["profiles"].as_a.should be_empty
      File.read(File.join(directory, "policy10/scaling_max_freq")).strip.should eq("3200000")
    end
  end

  it "rejects bad arguments and distinguishes profile creation from replacement" do
    ClockCapSpec.with_writer do |path, directory|
      client = ClockCap::SocketClient.new(path)
      ClockCapSpec.call(client, "save_profile", name: "work")
      expect_raises(ClockCap::Error, /already exists/) { ClockCapSpec.call(client, "save_profile", name: "work") }
      expect_raises(ClockCap::Error, /does not exist/) { ClockCapSpec.call(client, "replace_profile", name: "missing") }
      expect_raises(ClockCap::Error, /does not exist/) { ClockCapSpec.call(client, "delete_profile", name: "missing") }
      expect_raises(ClockCap::Error, /Profile names/) { ClockCapSpec.call(client, "save_profile", name: "../outside") }
      expect_raises(ClockCap::Error, /has no CPUFreq policy/) { ClockCapSpec.call(client, "set_cpu_cap", cpu: 8, max_khz: 3_000_000) }
      expect_raises(ClockCap::Error, /accepts caps/) { ClockCapSpec.call(client, "set_cpu_cap", cpu: 0, max_khz: 5_300_000) }
      expect_raises(ClockCap::Error, /accepts caps/) { ClockCapSpec.call(client, "set_cpu_cap", cpu: 0, max_khz: 399_999) }
      expect_raises(ClockCap::Error, /Invalid or missing max_khz/) { ClockCapSpec.call(client, "set_cpu_cap", cpu: 0, max_khz: "3 GHz") }
      expect_raises(ClockCap::Error, /Unknown argument/) { ClockCapSpec.call(client, "list_clock_caps", path: "/sys") }
      File.read(File.join(directory, "policy0/scaling_max_freq")).strip.should eq("3000000")
    end
  end

  it "serializes two agents trying to create the same profile" do
    ClockCapSpec.with_writer do |path, _directory|
      results = Channel(String).new
      2.times do
        spawn do
          ClockCapSpec.call(ClockCap::SocketClient.new(path), "save_profile", name: "work")
          results.send("saved")
        rescue ex : ClockCap::Error
          results.send(ex.message.to_s)
        end
      end
      [results.receive, results.receive].sort.should eq(["Profile work already exists", "saved"])
    end
  end
end

describe ClockCap::CPUFreq do
  it "rolls back every attempted policy if the driver reports a different cap" do
    ClockCapSpec.with_cpu_freq do |directory|
      cpu_freq = ClockCapSpec::RoundingCPUFreq.new(directory)
      caps = [
        ClockCap::Cap.new(0, [0, 4], 2_600_000_i64),
        ClockCap::Cap.new(10, [10, 11], 2_800_000_i64),
      ]
      expect_raises(ClockCap::Error, /reports 2750000 kHz.*Previous caps restored/) { cpu_freq.apply_profile(caps) }
      cpu_freq.policies.map(&.cap.max_khz).should eq([3_000_000, 3_600_000])
    end
  end

  it "checks profile topology and every policy's bounds before changing caps" do
    ClockCapSpec.with_cpu_freq do |directory|
      cpu_freq = ClockCap::CPUFreq.new(directory)
      first = ClockCap::Cap.new(0, [0, 4], 2_600_000_i64)
      bad_topology = ClockCap::Cap.new(10, [10], 2_800_000_i64)
      bad_cap = ClockCap::Cap.new(10, [10, 11], 5_300_000_i64)

      expect_raises(ClockCap::Error, /topology/) { cpu_freq.apply_profile([first, bad_topology]) }
      expect_raises(ClockCap::Error, /accepts caps/) { cpu_freq.apply_profile([first, bad_cap]) }
      cpu_freq.policies.map(&.cap.max_khz).should eq([3_000_000, 3_600_000])
    end
  end
end

describe ClockCap::MCP do
  it "handles the legacy handshake, discovery, calls, and recoverable errors over stdio" do
    ClockCapSpec.with_writer do |path, _directory|
      replies = ClockCapSpec.run_mcp(path, <<-JSON + "\n")
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        {"jsonrpc":"2.0","id":2,"method":"tools/list"}
        {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"set_cpu_cap","arguments":{"cpu":0,"max_khz":1}}}
        {"jsonrpc":"2.0","method":"tools/call","params":{"name":"set_cpu_cap","arguments":{"cpu":0,"max_khz":2000000}}}
        {
        {"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_clock_caps"}}
        JSON
      replies.size.should eq(5)
      replies[0]["result"]["protocolVersion"].as_s.should eq("2025-11-25")
      replies[1]["result"]["tools"].as_a.map(&.["name"].as_s).should eq([
        "list_clock_caps", "list_profiles", "show_profile", "apply_profile",
        "set_cpu_cap", "save_profile", "replace_profile", "delete_profile",
      ])
      replies[2]["result"]["isError"].as_bool.should be_true
      replies[3]["error"]["code"].as_i.should eq(-32700)
      replies[4]["result"]["structuredContent"]["policies"][0]["max_khz"].as_i.should eq(3_000_000)
    end
  end

  it "supports modern discovery and tool calls without a handshake" do
    ClockCapSpec.with_writer do |path, _directory|
      replies = ClockCapSpec.run_mcp(path, <<-JSON + "\n")
        {"jsonrpc":"2.0","id":"discover","method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}
        {"jsonrpc":"2.0","id":"save","method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"},"name":"save_profile","arguments":{"name":"build"}}}
        {"jsonrpc":"2.0","id":"bad","method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2030-01-01"}}}
        JSON
      discovery = replies[0]["result"]
      discovery["resultType"].as_s.should eq("complete")
      discovery["supportedVersions"].as_a.map(&.as_s).should contain("2026-07-28")
      discovery["_meta"]["io.modelcontextprotocol/serverInfo"]["name"].as_s.should eq("clockcap-mcp")
      replies[1]["result"]["structuredContent"]["name"].as_s.should eq("build")
      replies[2]["error"]["code"].as_i.should eq(-32022)
    end
  end
end
