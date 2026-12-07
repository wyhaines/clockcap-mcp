# ClockCap

ClockCap is a Linux MCP server for adjusting CPU frequency caps during heavy workloads. It reads and writes the kernel's CPUFreq policies and saves named sets of caps for reuse. The same Crystal binary runs the stdio MCP server and a shared local writer.

## Tools

| Tool | Arguments | Result |
| --- | --- | --- |
| `list_clock_caps` | | Live cap, minimum, hardware maximum, and CPU membership for each policy |
| `set_cpu_cap` | `cpu`, `max_khz` | Set the cap for the specified logical CPU's policy and report the applied value |
| `list_profiles` | | Saved profile names |
| `show_profile` | `name` | The policies, CPU membership, and caps saved in a profile |
| `apply_profile` | `name` | Apply the saved caps and report the resulting policies |
| `save_profile` | `name` | Snapshot the current caps under a new name |
| `replace_profile` | `name` | Atomically overwrite an existing profile with the current caps |
| `delete_profile` | `name` | Delete a saved profile |

Frequencies are integer kHz. For example, `{"cpu":10,"max_khz":3600000}` caps the policy for logical CPU 10 at 3.6 GHz. A policy can contain several logical CPUs. Setting its cap affects every CPU listed in the result.

Profile names are case-sensitive and use 1–64 ASCII letters, digits, underscores, or hyphens, starting with a letter or digit. `save_profile` requires a new name. `replace_profile` and `delete_profile` require an existing name. Use `apply_profile` to change live caps from a saved profile.

The writer serializes operations from different clients. It checks the current CPU topology and frequency bounds before applying a profile, verifies changed caps by reading them back, and attempts to restore the previous caps if a write fails. Stop any existing loop that writes the same CPUFreq caps before using ClockCap. Profiles persist in `/var/lib/clockcap-mcp/profiles`. Use `apply_profile` after a reboot or driver reset to restore a saved set of caps.

## Build and install

Build with Crystal 1.18 or later and Shards on Linux. There are no third-party shards.

```sh
shards build --release
crystal spec
```

On a systemd host, install the writer and grant the local account running the MCP client access to its Unix socket.

```sh
getent group clockcap >/dev/null || sudo groupadd --system clockcap
sudo usermod -aG clockcap "$(id -un)"
sudo install -m 0755 bin/clockcap-mcp /usr/local/bin/clockcap-mcp
sudo install -m 0644 systemd/clockcap-mcp.socket systemd/clockcap-mcp.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now clockcap-mcp.socket
```

Start a fresh login session after changing group membership. Membership in `clockcap` grants access to host CPU cap and profile operations. The MCP client launches the unprivileged stdio process. Systemd starts the writer on the first socket request.

Register this stdio server in your MCP client:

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

Call `list_clock_caps` to confirm the writer is reachable, then use `save_profile` to capture your current caps before tuning.

## Development

The specs use temporary CPUFreq trees. To run the writer in the foreground against your own fixture, pass a directory containing `policy*` subdirectories with `related_cpus`, `scaling_min_freq`, `scaling_max_freq`, and `cpuinfo_max_freq` files.

```sh
bin/clockcap-mcp daemon --socket /tmp/clockcap-demo.sock --cpufreq-root ./fixture --state-dir ./state
bin/clockcap-mcp serve --socket /tmp/clockcap-demo.sock
```
