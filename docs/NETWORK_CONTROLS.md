# Network controls on macOS

Open **Network** in the main toolbar or **Connections and policies** on an
active Quick Proxy. PortPilot uses native Swift and the macOS SDK. The
ordinary app does not install a daemon, change proxy settings or add a
certificate authority.

Open **Activity** to [record and compare network runs](ACTIVITY_RUNS.md).
This samples visible sockets independently of listener events and the threat
monitor. Closing the panel keeps an active recording running until you stop
it, quit the app or reach the recording limit.

| Surface | What PortPilot can do | What stays outside it |
| --- | --- | --- |
| Mac connections | Search the latest successful TCP snapshot by PID, name or address. A failed refresh marks previous results stale. | Short-lived connections between samples and details macOS withholds. |
| Managed listener | Pause, resume, disconnect, deny a source or block a listener. | Connections that bypass this listener. |
| Agent route | Launch proxy-aware clients with a separate gateway per Terminal. | A system VPN, process isolation, forced DNS routing or a guaranteed exit location. |
| Site firewall | Apply a named allowlist or block list on an agent route, or on named sockets for your account or a running process with the optional filter. | Existing connections, URL paths and traffic outside the selected scope. |
| Optional process filter | Request temporary pause or block rules for eligible new outbound socket flows after macOS approval. | Already-open sockets, unrelated processes, missing identity and TLS contents. |
| MCP | Read a temporary listener summary over stdio. | Traffic content, process identities, raw destinations and any control action. |

## Find a connection

Select **Mac connections** in **Network**. Press **⌘F** to focus the search
field. **All fields** looks for a substring in the process name, PID or either
numeric endpoint. For example, searching for `443` can also find `8443`.
Choose **Remote port** and enter `443` to match just that peer port.
**Local port** and **PID** also compare exact numbers. **Alert matches**
limits the results to observations flagged by your alert list. These filters
only change the displayed rows. **Reset** clears all three controls.

Press **⌘R** to refresh. Check the time of the last successful snapshot.
If a refresh fails, the previous rows stay visible with a warning. A row
can disappear between samples, and a PID can be reused.

## Manage a listener

1. Start Quick Proxy for your service. A route created under **New agent
   route** also appears in **Managed**. Wait for the listener to become ready.
2. **Pause** on a connection holds data and end-of-stream in both directions.
   Each direction retains at most one received chunk of up to 64 KiB in the
   relay. OS buffers and previously queued sends can still drain. The idle
   deadline remains active and clients may time out. **Resume** continues a
   live stream. **Disconnect** closes that pair and permits a later retry.
3. Listener **Pause** also rejects new clients. Listener **Resume** preserves
   individual holds. **Block** closes current pairs and rejects new arrivals
   before dialing a target. **Unblock** permits new attempts subject to the
   other rules. It cannot restore a closed socket.
4. Under **Policies**, deny an incoming IP or CIDR, or use the context menu
   on a connection or event. A matching live pair closes immediately. Up to
   64 deny rules apply in addition to the original admission policy. Removing
   one cannot expand the original allowlist. Denying loopback can cut off
   every local client. These rules reset when the listener stops.
5. **Events** retains up to 256 timestamped decisions with a connection ID,
   source and cumulative bytes where available. Turn off **Record events** to
   stop adding entries. **Clear** erases this ring only. Independent app
   diagnostics, live counters and HTTP capture have their own lifetimes.
   The same connection ID links to **Requests** when inspection is on.

The alert list and threat heuristics do not enforce these rules. The CLI
`pause` and `resume` commands affect a process, unlike a network hold.
For packet summaries use the existing port inspection action with your
current user permissions.

## Route two agents

Use two existing, trusted loopback proxy gateways. For example, if one
HTTP CONNECT gateway listens on 127.0.0.1 port 8101 and another SOCKS5
gateway listens on port 8102, create these routes with unused listener ports.

| Name | Gateway type | Gateway port | PortPilot port |
| --- | --- | ---: | ---: |
| UK | HTTP CONNECT | 8101 | 9101 |
| Japan | SOCKS5 | 8102 | 9102 |

Choose **Open Terminal** on each route, then start the corresponding agent
normally in that window. **Copy launch prefix** works for a single command
in an existing shell. Paste the prefix followed by the executable and its
arguments. The listener binds to IPv4 loopback. Opening Terminal creates
a private, short-lived launch file that uses the numeric listener port.
The label never becomes shell code. The child starts a login zsh with
lowercase and uppercase HTTP, HTTPS and ALL proxy variables and a loopback
exception. SOCKS5 uses `socks5h` with clients that support proxy DNS.

With no site rules PortPilot forwards opaque bytes to the chosen local gateway. Any local
process can connect to that port. Keep gateway authentication and TLS
validation enabled. Neither gateway reachability nor public exit country is
verified by a green listener indicator. Shell startup files, application
settings, helpers and connection reuse can change or bypass routing. A
failed route can produce a client error or a direct fallback depending on
the client. For strict network isolation, use a separately enforced network
boundary. Close the child shell before stopping or reusing its listener port.
Stop each gateway separately if you started it outside PortPilot.

## Block a site

1. Open **Network → Site firewall**. Choose the agent route by name and
   port. The optional filter build also offers **My apps · macOS filter**.
   For that scope, connect to the approved provider first.
2. Enter a hostname without a scheme, port, path or wildcard. Use ASCII or
   Punycode. Matching ignores capitalization and a trailing DNS dot.
3. Use **Exact host** for `metrics.example.test` alone. **Include subdomains**
   also covers `v2.metrics.example.test`. Neither selection covers
   `api.example.test` or `metrics.example.test.other.test`. Choose **Block…**
   or press **Return** in the hostname field, then confirm the scope.
   New connections are checked without decrypting TLS.
4. Type a name to check the selected policy without contacting the site.
   The most specific match gets the count. **Remove** deletes one rule.
   Check for a broader rule if the host still matches. **Clear policy**
   releases the entire selected list. Removing its last rule also releases it.

Each active list holds up to 64 names. Closing the sheet keeps rules
active. Neither the alert list nor the MCP share can create rules. Existing
connections stay open, including those reused for later requests.

### Prepare a policy offline

Open **Manage profiles** from the empty route or disconnected filter view.
Inside an active scope open **Profiles**. Choose **New profile** or
**Save current as**. Enter a name, choose a mode and paste one ASCII or
Punycode hostname per line under **Exact hosts** or **Include subdomains**.
Use each name once across both columns. Save and review the resulting list.

| Mode | Listed name | Other usable name |
| --- | --- | --- |
| Block listed | Denied | Allowed by this policy |
| Allow only listed | Allowed by this policy | Denied |

Build an allowlist before turning it on. Adding the first live allow rule
immediately denies every other eligible name in that scope. To apply a
prepared list, choose the route or filter target, open **Profiles**, select
the list, review the entries and click **Apply**. The confirmed copy replaces
the current policy in one change, clearing exceptions, counters and history.
Use this to switch modes without a gap between clearing and adding rules.

PortPilot keeps up to 16 profiles in `~/.portpilot/site-policies.json`.
The app directory uses mode 0700 and the file uses 0600. These permissions
do not encrypt site names. Profiles store an ID, label, mode and rule names
with their subdomain settings. Editing or deleting a saved profile leaves
active copies unchanged. Restarting PortPilot never activates a saved profile.
If another editor changed the selected profile, reopen **Profiles** to review
the newer copy. If the file fails validation, preserve it and check ownership
and permissions before restoring a known-good copy.

### Exceptions and decisions

**Exceptions** permits one exact name currently denied by this policy for
5, 15 or 60 minutes. Each active list supports 16 exceptions. **Revoke**
ends one immediately for new checks. Sleep counts towards the deadline.
An exception never overrides another policy. A tunnel opened during an
exception can remain usable after the deadline.

**Decisions → Record decisions in memory** keeps the latest 64 checks per
scope with time, outcome and the configured rule or exception name. A check
without a matching rule never records the destination name. This is separate
from listener events, Activity runs and the threat history. Recording starts
off. Turning it off clears the history. No decision rows or rule names are
sent through the MCP share. An allowed decision describes only this check,
and does not prove a connection was established.

Choose an outcome to narrow the history. Press **⌘F** to search configured
rule and exception names. If a parent rule for `example.test` matched
`api.example.test`, search for `example.test`. The unconfigured subdomain
is absent from the log. **Reset** restores all recorded rows, newest first,
without changing the policy or the recording setting. A blank search includes
checks that have no matching rule.

### What each scope covers

**Agent route.** All clients using that listener share its rules. While any
rule is active, new connections must use the route's named HTTP/1 CONNECT
or SOCKS5 CONNECT handshake. SOCKS5 clients can offer multiple methods.
PortPilot forwards the greeting unchanged and proceeds only when the gateway
selects the no-authentication method. Keep your gateway's security requirements intact.
Plain HTTP, numeric destinations, pipelined requests, unsupported handshakes
and HTTP headers over 16 KiB are refused. The gateway may see a TCP
connection and SOCKS5 greeting before the decision. A denied destination
is never forwarded. After the gateway grants a tunnel its contents are
opaque. The check covers the requested tunnel name only. The client can
still make direct connections or use a different gateway. Removing the
last rule restores transparent forwarding for new connections. Stopping
the route clears its list.

**Mac account and running processes.** In the optional build, choose
**My apps · macOS filter**, connect, then use **All my apps** to choose
your account or a running process. The filter can hold one account list
and up to 16 process lists. A process must be owned by the controller's
user and match the captured PID and start identity. A restart needs a
fresh selection. Helper processes have separate identities.

The filter checks the account list first, then the matching process list,
then separate pause or block rules from **Process policies**. The first
denial ends evaluation. A more specific exception cannot override an earlier
denial. Eligible flows without a usable hostname increment the skipped count
for each applicable list and still go through process policy.
Missing user identity, other accounts and other flow types are outside
the count. A zero count cannot prove a site was never contacted. There
is no DNS lookup, shared-IP expansion or URL inspection. Disconnecting the
site controller, quitting the app or losing the provider clears the list
when the provider observes the disconnect. Reconnect and verify before
relying on a rule. Account filtering still needs signed on-device testing.

In **Process policies**, use **⌘F** to find a process and **⌘R** to refresh
the snapshots. If connection discovery failed, refresh successfully before
pausing or blocking new flows. **Release** remains available for an existing
rule. Resetting the destination fields clears the IP and port restrictions
for the next rule. It leaves existing rules unchanged.

## Read-only MCP

Select a managed listener and choose **MCP → Share for 10 minutes**.
Configure a local stdio host to run the matching CLI with the displayed ID.

```sh
portpilot network-mcp --grant <share-uuid>
```

The server supports the [MCP 2025-11-25 lifecycle](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle)
and exposes one zero-argument tool, `portpilot_network_summary`. It reports
the listener policy, individual holds, open-flow byte totals, rule count,
event recording status, evictions and the latest 24 event kinds in time order.
Retained HTTP counts and parser gap counts are absent when inspection is off.
They describe the current capture window. They cannot establish completeness.

The app answers over a private Unix socket under a 0700 directory. Both ends
check the peer user. Any process under that account may be able to read an
active share. The host can forward results to a remote model. There is no
admin TCP port. Neither the grant ID nor the tool arguments can select another
listener through an existing MCP session. Input lines are capped at 64 KiB.
The app sends a fixed schema under 4 KiB without request strings or addresses.

**Revoke access**, selecting another listener, closing Network, stopping
the listener or reaching the deadline ends future reads. Previously sent
results remain with the host. Expired and unavailable shares return a tool
error. The app must remain open. No restart restores a share.

## Optional system extension

The default Xcode project has no process filter. The separate
[project-network.yml](../project-network.yml) configuration embeds a
[macOS content filter](https://developer.apple.com/documentation/networkextension/filtering-network-traffic)
in `PortPilot Network.app`. It requires the appropriate host and provider provisioning
profiles, signing team, network extension and installation entitlements, the
shared app group, and macOS approval. See Apple's
[deployment matrix](https://developer.apple.com/documentation/technotes/tn3134-network-extension-provider-deployment).
The [signed build check](#developer-id-test-build) verifies both bundles.
Activation, a live XPC connection to the provider and OS flow delivery
require the [operator-assisted checks](#operator-assisted-loopback-checks).

In that build, **Network → Process policies → Enable filter** requests
activation. If the filter is already enabled, use **Connect**. Choose a PID
from a recent sample. Leave the destination fields empty for the selected
process or scope the rule to one IP or subnet and/or port. Release a rule
before changing its scope. Missing destination information skips scoped rules
that require it. There is no DNS lookup for IP rules.

- One controller can hold up to 64 process rules. Both XPC ends require
  the expected Apple-anchored signing team and bundle identifier. A rule
  checks the direct socket creator's audit token, user and captured process
  start identity. A failed identity check allows traffic. Reused PIDs cannot
  inherit an old rule on the basis of their number alone. Helpers have
  separate identities. User-space identity checks still have a race.
- **Pause new** holds eligible new flows for up to 30 seconds. Up to 64
  flows can be held across rules. Excess flows are allowed and counted.
  **Block new** drops matching new flows for five minutes and drops held
  flows on that same rule. No rule auto-renews. The filter explicitly asks
  macOS for loopback destinations 127.0.0.1 and ::1.
- **Release** lets held flows proceed. Closing the process policy sheet disconnects
  its controller and releases process rules when the provider observes the disconnect.
  Site firewall rules use a separate connection and stay in effect.
  Stopping the provider ends both controller sessions. After a restart,
  reconnect and apply any rules you still want.
  A client timeout can occur first. If status is unknown, reconnect and
  verify. **Disable filter** reads the provider identifier and enabled state
  back from macOS even if the provider disconnects during the save. Enabling
  also requires socket filtering in the saved configuration. Check System
  Settings if the change is unconfirmed. Disabling the filter ends both
  account and process policies. Agent
  route rules stay active. The extension stays installed. Check System Settings if approval
  or removal is pending.

Filtering a socket does not expose HTTPS messages. For supported local
HTTP/1 requests and responses including headers and bounded bodies, see
[HTTP inspection](HTTP_INSPECTION.md). No server edits are needed to use
connection controls. No model is in the decision path.

## Local checks

With XcodeGen, the resolved packages and existing local caches:

```sh
swift test --disable-automatic-resolution --skip-update --disable-prefetching
swift build --product portpilot --disable-automatic-resolution --skip-update --disable-prefetching
bash scripts/check-network-filter.sh
```

On macOS, add `--filter FilterSessionTests` to the Swift test command to
exercise the app client and provider over anonymous, same-process XPC
with synthetic flow identifiers. Tests cover rule ownership, scope changes,
hold and drop counts, account and process precedence, exceptions,
large replies, disconnection, process exit and shutdown. An in-memory
preferences fixture checks that a disconnect during a save cannot replace
the macOS confirmation. Tests never change filter preferences or register
a Mach service. Signed peer validation and
macOS flow delivery require the operator checks below.

`bash scripts/check-network-filter.sh` expects an existing ArgumentParser checkout in
`build/dd/SourcePackages`. It stages the optional project in a private
directory under `build/`, disables signing, builds the host, and checks
the embedded executable, provider registration and requested entitlements.
It never launches the app or installs a filter. Normal release scripts do
not ship this variant.

### Developer ID test build

The test bundle is named `PortPilot Network.app` and uses separate bundle
identifiers. The standard `PortPilot.app` keeps `com.portpilot.app`. The two
builds can still access shared user files, so use an isolated test account.

Install two macOS Developer ID provisioning profiles in Xcode. Both must
cover the same valid Developer ID Application certificate, the
`content-filter-provider-systemextension` entitlement and the shared
`<TeamID>.com.sriinnu.portpilot.network.filter` app group.

| Target | Explicit application ID | Additional entitlement |
| --- | --- | --- |
| Host | `com.sriinnu.portpilot.network` | `com.apple.developer.system-extension.install` |
| Provider | `com.sriinnu.portpilot.network.filter` | None |

```sh
/usr/bin/python3 -B scripts/test_network_filter_signing.py
bash scripts/check-network-filter.sh --signed
```

The first command tests profile selection and bundle verification with
synthetic data and simulated tool responses. The second
uses installed profiles in the Xcode UserData and MobileDevice locations.
Set `DEVELOPMENT_TEAM` if several teams are present. To pin profile names
or UUIDs, set `PORTPILOT_HOST_PROFILE` and `PORTPILOT_FILTER_PROFILE`.
Otherwise the check chooses the latest expiry for each target on a single
eligible certificate. Missing, incompatible or ambiguous signing assets
stop the build. No automatic provisioning or unsigned retry runs.

The signed mode stages a Release build under `build/`. It verifies both code
signatures against the selected certificate, team and identifiers. It checks
the embedded profiles, Mach service, provider class and executable names.
The provider must cover each host architecture. The verifier checks the
hardened runtime and signed entitlements on every slice of both binaries
before reporting the build path. This local build skips the timestamp
service and has no notarization or distribution approval. Stop if macOS
requires additional approval or a notarized build. Keep system protections
enabled and preserve the installed app.

### Operator-assisted loopback checks

Use an isolated test Mac or account with Guard off, no existing PortPilot
policies and no production traffic. The fixture starts two disposable
Network.framework clients and one IPv4 loopback listener. It holds a
connection for each PID so the clients appear in the connection snapshot.
Each check sends a unique value over a fresh connection. Only the operator
changes filter settings.

1. Run `/usr/bin/python3 scripts/filter_loopback.py baseline` first. It
   checks two clients, a replacement, a second loopback port and data
   over existing connections without activating a filter.
2. With the verified build installed in the isolated test environment,
   enable the filter and complete macOS approval. Confirm **Connect**
   returns a provider response. If approval or connection fails, stop.
3. Run `/usr/bin/python3 scripts/filter_loopback.py process`. Refresh the
   process list, use the displayed PIDs, and follow the prompts. Check
   pause, release, a confirmed drop and automatic expiry. For the block,
   use the exact IP and target port printed by the script. It checks that
   the original socket remains usable, the same client can reach the
   control port and the other client can reach the target. Closing the
   panel must restore new connections. Disable the filter and verify its state.
4. For site checks the isolated Mac must already map both
   `blocked.portpilot.test` and `sibling.portpilot.test` exclusively to
   `127.0.0.1` in `/etc/hosts`. The client checks these mappings before
   using a name. The fixture never edits the hosts file.
5. Re-enable the filter and run `/usr/bin/python3 scripts/filter_loopback.py sites`.
   Check exact-name refusal, sibling access, skipped IP-only flows,
   account precedence, temporary exceptions, revocation, process exit
   and disconnect. Verify the filter is disabled afterwards.

A target timeout alone proves no denial. Confirm the corresponding drop
counter or decision for each blocked request. A missing hostname is a
coverage gap. On any failure, release test rules, disconnect **My apps**,
disable the filter and check System Settings. Disabling leaves the system
extension installed.
