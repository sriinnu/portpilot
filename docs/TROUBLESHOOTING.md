# Troubleshooting

## Report a connection problem

Record two observations a few seconds apart. In the Mac app, open **Network →
Mac connections**. In the terminal, run `portpilot connections` twice. Either
view is enough. Note any active filters, stale data warnings or scan errors.

The CLI table groups connections by PID. **REMOTE** shows one example from
the group and **COUNT** shows the total. If the example changes, the original
connection may still be open. A short connection can also fall between scans.

### Example report

All names, PIDs and addresses below are fictional. Substitute consistent
aliases for your own details. Use **Settings → About** for the app version
or the installed package version or source revision for the CLI.

> **Environment** — PortPilot 3.6.0, macOS 15.5, Apple silicon, CLI, no filters.
>
> **Steps** — I opened one persistent test connection in `SampleClient`.
> I ran `portpilot connections` twice, five seconds apart. The client
> reported that the same socket stayed open.
>
> **Expected** — Both scans show `SampleClient` (PID 101) with one connection
> to `192.0.2.10`.
>
> **Observed** — The first scan matched. The second showed that address under
> `SampleHelper` (PID 102), count 1. The original row disappeared. No scan
> errors. This happened twice in three attempts.

### Before posting publicly

Prefer a typed summary. For screenshots, crop to the relevant rows, cover
private fields with solid blocks and inspect the exported image. Remove
unrelated windows, notifications and terminal prompts. For copied text,
keep only the fields needed to compare the two observations.

Replace real IPs, domains, machine and user names, private process names,
paths and PIDs. Keep aliases consistent across scans. Remove command arguments,
tokens, cookies, headers and request bodies. Leave out raw JSON, logs and
packet captures. Never share a full connections dump.
