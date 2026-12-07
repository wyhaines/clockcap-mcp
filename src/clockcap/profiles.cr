require "./cpu_freq"

module ClockCap
  record Profile, name : String, caps : Array(Cap) do
    include JSON::Serializable
  end

  class Profiles
    NAME_PATTERN = /\A[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}\z/

    def initialize(@directory : String)
      Dir.mkdir_p(@directory, mode: 0o700)
    end

    def names : Array(String)
      Dir.children(@directory).compact_map do |file|
        next unless file.ends_with?(".json")
        name = File.basename(file, ".json")
        name if NAME_PATTERN.matches?(name)
      end.sort!
    end

    def read(name : String) : Profile
      profile = Profile.from_json(File.read(path_for(name)))
      raise Error.new("Profile #{name} contains a different name") unless profile.name == name
      profile
    rescue ex : File::NotFoundError
      raise Error.new("Profile #{name} does not exist")
    rescue ex : JSON::ParseException | JSON::SerializableError
      raise Error.new("Profile #{name} could not be read: #{ex.message}")
    end

    def save(profile : Profile, *, replace : Bool) : Profile
      path = path_for(profile.name)
      exists = File.exists?(path)
      if replace && !exists
        raise Error.new("Profile #{profile.name} does not exist")
      elsif !replace && exists
        raise Error.new("Profile #{profile.name} already exists")
      end

      File.tempfile("profile-", nil, dir: @directory) do |file|
        begin
          profile.to_pretty_json(file)
          file.puts
          file.fsync
          File.rename(file.path, path)
        ensure
          File.delete?(file.path)
        end
      end
      profile
    end

    def delete(name : String) : Nil
      raise Error.new("Profile #{name} does not exist") unless File.delete?(path_for(name))
    end

    private def path_for(name : String) : String
      unless NAME_PATTERN.matches?(name)
        raise Error.new("Profile names must be 1–64 ASCII letters, digits, underscores or hyphens, starting with a letter or digit")
      end
      File.join(@directory, "#{name}.json")
    end
  end
end
