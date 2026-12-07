# ClockCap

[![ClockCap CI](https://img.shields.io/github/actions/workflow/status/wyhaines/clockcap-mcp/ci.yml?branch=main&style=for-the-badge&logo=github)](https://github.com/wyhaines/clockcap-mcp/actions/workflows/ci.yml)
[![GitHub release](https://img.shields.io/github/release/wyhaines/clockcap-mcp.svg?style=for-the-badge)](https://github.com/wyhaines/clockcap-mcp/releases)
![GitHub commits since latest release (by SemVer)](https://img.shields.io/github/commits-since/wyhaines/clockcap-mcp/latest?style=for-the-badge)

ClockCap is a small Linux MCP server for managing CPU frequency caps when you are running heavy workloads. It talks directly to the kernel's CPUFreq policies, lets you adjust caps on the fly, and saves named profiles so you can switch between configurations without having to remember the numbers. Both the unprivileged stdio MCP server and the shared local writer live in the same Crystal binary.

## Tools

| Tool | Arguments | Result |
| --- | --- | --- |
| `list_clock_caps` |  | Live cap, minimum, hardware maximum, and CPU membership for each policy |
| `set_cpu_cap` | `cpu`, `max_khz` | Set the cap for the specified logical CPU's policy and report the applied value |
| `list_profiles` |  | Saved profile names |
| `show_profile` | `name` | The policies, CPU membership, and caps saved in a profile |
| `apply_profile` | `name` | Apply the saved caps and report the resulting policies |
| `save_profile` | `name` | Snapshot the current caps under a new name |
| `replace_profile` | `name` | Atomically overwrite an existing profile with the current caps |
| `delete_profile` | `name` | Delete a saved profile |

All frequencies are expressed in integer kHz -- for example, `{"cpu":10,"max_khz":3600000}` caps the policy containing logical CPU 10 at 3.6 GHz. Because a single CPUFreq policy often covers several logical CPUs, changing its cap will affect every CPU listed in the response, not just the one you passed in.

Profile names are case-sensitive and can be 1–64 characters long using ASCII letters, digits, underscores, or hyphens, as long as they start with a letter or digit. `save_profile` expects a name that doesn't exist yet, while `replace_profile` and `delete_profile` expect one that does. When you want to actually load a saved profile onto the machine, use `apply_profile`.

Under the hood, the writer serializes requests across clients so nothing steps on each other. Before applying a profile, it checks the current CPU topology and frequency bounds; after writing a cap, it reads the value back to verify that it stuck, and attempts to roll back to the previous caps if something fails mid-write. If you already have another script or loop writing to the same CPUFreq caps, you'll want to stop it before using ClockCap so the two aren't fighting over the same files. Saved profiles live in `/var/lib/clockcap-mcp/profiles` and persist across reboots, so you can just call `apply_profile` after a reboot or driver reset to put things back where you want them.

## Build and install

### Download a prebuilt binary

Download the archive matching `uname -m` (`x86_64` or `aarch64`) and `SHA256SUMS` from [GitHub Releases](https://github.com/wyhaines/clockcap-mcp/releases). Each archive includes a statically linked Linux binary and the systemd unit files.

```sh
sha256sum --check --ignore-missing SHA256SUMS &&
  tar -xzf "clockcap-mcp-linux-$(uname -m).tar.gz" &&
  cd clockcap-mcp
```

### Build from source

You'll need Crystal 1.18 or later and Shards on Linux. There are no third-party shard dependencies to pull in.

```sh
shards build --release
crystal spec

```

### Install the writer

On a systemd host, install the binary and unit files, then add the local account that runs your MCP client to the `clockcap` group so it can talk to the writer's Unix socket.

```sh
getent group clockcap >/dev/null || sudo groupadd --system clockcap
sudo usermod -aG clockcap "$(id -un)"
sudo install -m 0755 bin/clockcap-mcp /usr/local/bin/clockcap-mcp
sudo install -m 0644 systemd/clockcap-mcp.socket systemd/clockcap-mcp.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now clockcap-mcp.socket

```

You will need to start a fresh login session for the group change to take effect. Keep in mind that membership in `clockcap` is what grants access to host CPU cap and profile operations. From there, your MCP client just launches the unprivileged stdio process, and systemd will spin up the writer automatically on the first socket request.

Register the stdio server in your MCP client configuration:

```json
{
  "mcpServers": {
    "clockcap": {
      "command": "/usr/local/bin/clockcap-mcp",
      "args": ["serve"]
    }
  }
}

```

Once it's wired up, call `list_clock_caps` to make sure the writer is reachable. It's a good idea to run `save_profile` right away to snapshot your baseline caps before you start tuning anything.

## Development

The test suite runs against temporary CPUFreq directory trees rather than touching your live system. If you want to run the writer in the foreground against your own fixture, point it at a directory containing `policy*` subdirectories with `related_cpus`, `scaling_min_freq`, `scaling_max_freq`, and `cpuinfo_max_freq` files:

```sh
bin/clockcap-mcp daemon --socket /tmp/clockcap-demo.sock --cpufreq-root ./fixture --state-dir ./state
bin/clockcap-mcp serve --socket /tmp/clockcap-demo.sock

```

![GitHub code size in bytes](https://img.shields.io/github/languages/code-size/wyhaines/clockcap-mcp?style=for-the-badge)
![GitHub issues](https://img.shields.io/github/issues/wyhaines/clockcap-mcp?style=for-the-badge)
