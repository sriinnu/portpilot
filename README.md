# <img src="assets/brand/portpilot-app-icon.png" width="104" height="104" align="middle" alt=""> PortPilot

Find the process holding a port, see who connected to it, and compare what
changed between two runs. Use the macOS menu bar app, the `portpilot` CLI
or the `portpilot-tui` terminal interface.

[☆ Star on GitHub](https://github.com/sriinnu/portpilot) · [♥ Sponsor PortPilot](https://github.com/sponsors/sriinnu)

[Install](#installation) · [CLI reference](#cli-reference) · [Platform support](#platform-support) · [Security](docs/wiki/Security-Measures.md) · [Architecture](ARCHITECTURE.md) · [Changelog](CHANGELOG.md)

To check a busy development port without interrupting the service, run

```sh
portpilot list --start 3000 --end 3000
portpilot pid 3000
```

In the app, select a listener to inspect its owner and connections. Pausing
or stopping the process affects **all** its ports. To control traffic through
one local proxy, select that listener in **Network** instead.

## Network tools in this source tree

| What you want to do | Where to start | What it covers |
| --- | --- | --- |
| Inspect a request and its response | [Quick Proxy](docs/HTTP_INSPECTION.md#quick-proxy) | Supported HTTP/1 traffic routed through the inspector. Body capture is opt-in. |
| Give two agents different routes | [New agent route](docs/NETWORK_CONTROLS.md#route-two-agents) | Proxy-aware clients using your local HTTP CONNECT or SOCKS5 gateways. |
| Block a hostname or make a temporary exception | [Site firewall](docs/NETWORK_CONTROLS.md#block-a-site) | New tunnels on the selected agent route. Direct connections bypass it. |
| Compare two tasks | [Activity runs](docs/ACTIVITY_RUNS.md) | Sampled sockets across the Mac. Other apps can affect the comparison. |

**Optional macOS filter.** Process and account rules for new outbound
sockets require a [separately provisioned build](docs/NETWORK_CONTROLS.md#developer-id-test-build)
and macOS approval. The standard app build omits the extension. Hostname
rules depend on the name macOS supplies. The filter cannot read encrypted
HTTPS payloads. The alert list only flags observations. To verify a filter
on an isolated Mac, follow the [loopback checks](docs/NETWORK_CONTROLS.md#operator-assisted-loopback-checks).

## Seven interfaces. One local utility.

Choose a layout in **Settings → Appearance → Workspace layout** or from the
workspace layout picker. Each layout has its own default colors and menu-bar
panel. You can apply its recommended fonts from **Fonts** or keep your current
choices. Pick a [color skin](#themes-and-json-skins-on-macos) to keep the same
colors across layouts.

| Direction | Workspace |
| --- | --- |
| 01 Instrument | Quiet sidebar, listener rows, and process inspector |
| 02 Relay | Dense console, horizontal navigation, selected-process tray |
| 03 Fieldwork | Services grouped by observed repository or working directory |
| 04 Focus | Narrow navigation rail, master list, full process inspector |
| 05 Shell | Monospaced workspace, manual-page header, navigation prompt |
| 06 Play | Rounded service tiles and an inspector |
| 07 Orbit | Spatial listener selection map with an equivalent list view |

Relay, Shell, and Orbit use dark appearance. The other directions follow the
appearance preference. Fonts can be customized after choosing a direction.
Orbit shows up to nine nodes; List shows every matching listener and is also
used when the map has insufficient space. Small workspaces open the inspector
from the selected-process tray. Project groups reflect observed metadata, not
an inferred trust relationship. Bind scope is not invented when unavailable.

Shell accepts `help`, `ports` / `ls`, `find <text>`, `inspect <port>`, `refresh`,
`observations`, `schedules`, and `clear`. It is a navigation prompt, not a system
shell. Process signals, proxies, and cron execution stay in their existing
deliberate controls. An ambiguous port requires selecting the exact process.

The [Padma app icon](assets/brand/portpilot-padma.png) shows four ports
connected to a hub and one path through a firewall. The menu bar and the
smallest icons use a simplified lotus with three connected ports.
Run `swift scripts/generate_brand.swift` from the repository root on macOS
to rebuild the icons and [README artwork](assets/brand). The
[interactive design studies](docs/design/2026-10-ui-directions/index.html)
use sample data and never control the OS.

### Themes and JSON skins on macOS

Open **Settings → Appearance → Color skin** and select a thumbnail. Compare light and
dark colors side by side, then press Return to apply or Escape to cancel.
[**Astra**](docs/skins/Astra.json) uses an indigo accent on cool light surfaces and a cyan accent on
midnight-blue dark surfaces.
A skin overrides the colors of the current interface and stays in use when
you switch layouts. Applying a skin keeps your fonts, icon pack, layout and
appearance preference. The colors cover the main and Settings windows, title bars,
toolbars, sidebars, menu-bar panel, tables and app sheets. macOS draws native
alerts, file pickers, menu items and standard control details.
**Use layout colors** brings back the layout’s original palette.

<img src="docs/skins/Previews.png" alt="Light and dark previews of Padma, Monsoon, Sandalwood and Amethyst" width="510">

| Editable JSON | Light accent | Dark accent |
| --- | --- | --- |
| [Padma](docs/skins/Padma.json) | Indigo | Mint |
| [Monsoon](docs/skins/Monsoon.json) | Teal | Sky blue |
| [Sandalwood](docs/skins/Sandalwood.json) | Chestnut | Amber |
| [Amethyst](docs/skins/Amethyst.json) | Plum | Pink |

To make a skin, use **Export Padma…** or **Export skin…**, edit the JSON in
a text editor, then choose **Import JSON…**. PortPilot keeps one active copy
in local preferences. Export it before replacing it if you want to keep it.
Edits to the file take effect when you import and apply it again.

- Use a regular JSON file up to 16 KiB with `version` set to `1`, a single-line
  `name` (1–40 characters, up to 256 UTF-8 bytes), and both `light` and `dark`.
- Each mode takes exactly five `#RRGGBB` colors. `window` fills the workspace,
  `surface` fills panels, `chrome` colors bars, `accent` highlights controls
  and `onAccent` colors text on solid accents.
- Keep the accent at least 4.5:1 against all three backgrounds and against
  `onAccent`. Each background needs at least 7:1 against black in light mode
  or white in dark mode. These checks cover the supplied colors. System controls,
  warning colors and translucent overlays can render differently.
- The importer rejects unsupported fields and leaves your current skin in place
  if validation fails. If saved data is unreadable, launch uses interface colors.

## Direct controls and packet summaries

Select a listener in the menu-bar popup or main window for **Pause/Resume** and
**Stop…**. These act on the owning process, including its other ports.
Pause keeps sockets occupied. Stop requires an inline confirmation and the
existing fresh process-identity checks. The app refuses its own process and
missing identities in these quick controls.

The waveform button opens **Packet inspection** for a TCP/UDP port. Choose an
interface and explicitly start a capture: at most 10 seconds / 200 packets,
with a 128 KiB text buffer. Stop, closing the panel, and application shutdown
request capture cancellation; results distinguish failures and partial output.
Only one capture runs at a time.

This uses macOS's system tcpdump with numeric names, non-promiscuous mode,
96-byte snapshots, and quiet summary output. It displays endpoints and protocol
summaries, not payloads, decrypted HTTPS, a complete byte counter, or PID
attribution. Raw snapshots may include initial payload bytes inside tcpdump;
they are not sent to the app as raw data or saved. Endpoint metadata remains
private session memory. No automatic start, privileged helper, or elevated
runtime is provided. If the current user cannot access capture devices, the
feature reports that limitation. This capability is macOS-app-only.

### Inspect local HTTP and HTTPS (source build)

Click **Requests** beside a TCP listener or choose **View requests** from
its menu. For an [opted-in Node development server](docs/HTTP_INSPECTION.md#direct-server-inspection),
PortPilot reads incoming requests from the process after TLS. Clients keep
their normal address and certificate trust. The bundled helper needs a
one-time change to the server. Use test data because other processes running
in your Mac account can also read that server's development feed.

The same action can open an existing Quick Proxy route for that port.
Selecting a PID alone cannot reveal an arbitrary app's HTTPS content or
recover older requests.

#### Quick Proxy

Quick Proxy includes a native HTTP/1 inspector. It can also act as the HTTPS
endpoint for an explicitly configured development client. No companion app,
system proxy change or system certificate installation is required.

1. Select the TCP listener for a development service you control, for example
   an HTTP server listening on IPv4 loopback port 3000.
2. Open **Overview → Quick Proxy → Inspect HTTP**, enter a different unused
   listen port such as 9001 and choose the client and service protocols.
   **Summary** hides paths. **Full details** records URLs, headers and bodies
   in memory. Use synthetic data because these can contain secrets.
   Choose **Start inspection**.
3. When the listener is ready, point your test client at the displayed address,
   for example `http://127.0.0.1:9001`. For HTTPS, save the public certificate
   and give it to the client for this session using the displayed curl example.
   PortPilot forwards the original HTTP bytes, including Host. Direct
   connections to port 3000 bypass it.
4. Open **Requests → Details** to compare headers, text, JSON or hex side by
   side. Choose a connection ID to follow one connection. If PortPilot observed a new
   TCP listener during inspection, the inspector compares response times and
   errors on both sides of that observation when both have samples.
5. Point your client back at the original service before choosing **Stop
   inspection**. Closing the sheet leaves forwarding running. Stop drops the
   session history and closes its connections.

Each inspection keeps 200 summaries, at most 1 MiB per body and 16 MiB of
bodies in total. Unreported TLS traffic, HTTP/2 and upgraded traffic stay opaque. See
[HTTP inspection](docs/HTTP_INSPECTION.md) for limitations and the native roadmap.

### Network controls

Open PortPilot from Applications to see **Overview**. Login launches
stay in the menu bar. Click the menu bar icon and choose **Overview**
to bring the dashboard back.

**Countries** uses a [bundled offline country database](docs/NETWORK_CONTROLS.md#map-remote-endpoints)
from [DB-IP](https://db-ip.com). Select a marker or group for the remote IP and port, local socket,
app and PID. Zoom with a pinch or **+** and **−**, then drag to pan.
Choose **Show This Mac** to add an approximate pin using macOS Location Services.
PortPilot keeps the pin in memory until you hide it or quit.
Switch to **Ports** or choose a process to filter **Connections**.
Country and direction are estimates. PortPilot never submits peer IPs
to a location API.

Traffic comes from local process counters. Gaps, resets and short-lived
processes can leave bytes uncounted. Allowed and blocked counts cover
retained site decisions in the selected window. A dash means no receipts
are available.

**Overview → Website Inspector → View sample** opens a fictional route
offline. Click a country or redirect to see IPs, ports, network and
certificate details. **Check spelling** checks the host locally.
For a real [remote report](docs/NETWORK_CONTROLS.md#inspect-a-website),
review the URL and confirm an unlisted Cloudflare URL Scanner submission.
Cloudflare sees your IP and the URL. Anyone with the report ID can see
the results. Avoid personalized links. **Remote preview** is a separate
[read-only screenshot](docs/NETWORK_CONTROLS.md#request-a-remote-preview)
using your Cloudflare account. You review the outgoing URL before
sending it. These checks cannot establish that a site is safe.

Open **Connections**, **Firewall** or **VPN** directly from the menu bar or
the main window. **Security** shows monitoring alerts. **Connections → Mac
connections** shows a sampled view. Select a row for both endpoints. A
port number cannot establish TLS. For an inspected Quick Proxy, open its
**Requests** and select a recorded exchange to see available handshakes.
Press **⌘F** to search, or choose **PID**, **Local port** or **Remote port**
for an exact match. **Alert matches** shows connections flagged by the
alert list. It does not block them. Use **⌘R** for a fresh snapshot.

Choose a Quick Proxy listener to pause both directions, disconnect a client,
deny a source IP or subnet, or block the whole listener. **Events** shows
the latest 256 events and links a TCP connection to its captured HTTP requests.

If a connection disappears or shows the wrong process, use the
[short bug report template](docs/TROUBLESHOOTING.md#report-a-connection-problem)
for the Mac app or `portpilot connections`. A full network dump is unnecessary.

**VPN** shows the local connection state of profiles visible to macOS.
Use **Open VPN Settings** or the provider’s app to connect. For a single
Terminal, choose **New route** and supply an existing local HTTP CONNECT
or SOCKS5 proxy, then choose **Open Terminal**. Only proxy-aware clients use
that route. A VPN profile alone doesn’t supply a local proxy. PortPilot
doesn’t supply VPN exits or verify geography.

**Firewall** can block listed hostnames or allow only listed
names. Match an exact host such as `metrics.example.test` or include all
its subdomains. Use **Manage profiles** to prepare a list offline, or
**Profiles** within a scope to review and apply one. Saved profiles never
activate automatically. **Exceptions** allows one exact name for 5, 15 or
60 minutes. In **Decisions**, turn on recording to review the latest 64
checks in memory. Filter by outcome or search configured rule and exception
names. Turning recording off clears the history.

In **Network**, select an agent route and open **Route rules** to apply a
policy to its proxy-aware clients. For a dry run before connecting the Mac
filter, [test a hostname rule offline](docs/NETWORK_CONTROLS.md#block-a-site).
While any rule is active, new tunnels on that route must use HTTP CONNECT or
unauthenticated SOCKS5 CONNECT with a hostname. Plain HTTP and IP targets
are refused. Existing tunnels and direct connections are unaffected.
With the optional approved filter you can also target your Mac account
or one running process. It checks new outbound sockets when macOS supplies
a hostname. This path still requires signed on-device acceptance.

**MCP** grants read-only access to one listener's counts and event types for
up to ten minutes. See [Network controls](docs/NETWORK_CONTROLS.md) for setup,
scope, limits and recovery.

### Activity runs on macOS

Open **Network → Activity**, name a run, click **Record** and start a task.
Use **Map** to rewind through observed ports and peers or **Changes** to
jump to a sample. Stop, repeat the task and choose **Compare** to see
relationships observed in only one run. A run covers visible sockets across
the Mac. Other apps can contribute to the difference.

Runs are temporary unless you choose **Save on Mac**. In **Session**, link a
saved run to a Lakshmana Rekha session or a Chitragupta task and lane. Reuse
those IDs on a second run to compare them directly. You supply the IDs.
PortPilot doesn't contact either app or attribute sockets to a task.

`portpilot activity` lists saved summaries without session IDs. Only
`portpilot activity --run "$RUN_ID" --linked` or **Copy linked report**
includes them in a report. Right-click a saved run to copy its command.
See [Activity runs](docs/ACTIVITY_RUNS.md) for examples, storage and schemas.

## Requirements

| Component | Requires |
|-----------|----------|
| macOS app | macOS 13.0+, Xcode 15+, Swift 5.9+, [xcodegen](https://github.com/yonaskolb/XcodeGen) |
| CLI / TUI | Swift 5.9+ (macOS; selected Linux/WSL paths; native Windows planned/partial) |
| npm scripts | Node.js 18+ (optional wrappers around the build commands) |

## Installation

### Homebrew (macOS app only)

```bash
brew install --cask sriinnu/tap/portpilot
```

Installs `PortPilot.app` to `/Applications`. Cask source: [sriinnu/homebrew-tap](https://github.com/sriinnu/homebrew-tap). The cask installs only the app — build the CLI and TUI from source.

### GitHub Releases

Download from the [releases page](https://github.com/sriinnu/portpilot/releases).
Public releases use a verified signed main commit and signed annotated version
tag. The local signed handoff contains:

- PortPilot-macOS-app.zip — Developer ID signed app. From 3.5.8 it is also notarized and stapled; `RELEASE.txt` states the notarization status of each release.
- portpilot-macos-cli.zip and portpilot-macos-tui.zip — Developer ID signed universal macOS binaries.
- SHA256SUMS.txt and RELEASE.txt — archive checksums and the audited tag/commit.

GitHub Actions artifacts are internal validation builds and are not public
release assets. Linux CLI/TUI are tested in CI and can be built from source;
this signed macOS handoff does not publish Linux binaries. Notarization and npm
publishing require separate authorization. CI never publishes to npm: on a
published release, `npm-publish.yml` only *stages* the version (trusted
publishing, provenance, no token), and it goes live after the maintainer runs
`npm stage approve <id>` with 2FA. The fallback local publish runs
`PORTPILOT_NPM_PUBLISH_APPROVED=1 npm publish` from signed main
and refuses unless the matching signed annotated tag points at HEAD.

### Build from source (macOS: app + CLI + TUI)

```bash
git clone https://github.com/sriinnu/portpilot.git
cd portpilot
npm run release
```

Builds all three products and installs `PortPilot.app` to `/Applications`, `portpilot` and `portpilot-tui` to `/usr/local/bin`.

App only, without npm:

```bash
./scripts/dev-install.sh           # xcodegen + xcodebuild Release + install to /Applications
./scripts/dev-install.sh --clean   # same, after wiping .build and DerivedData
```

### Build from source (Linux / WSL: CLI + TUI)

Install Swift via [Swiftly](https://www.swift.org/swiftly/documentation/swiftly/getting-started/) if not present:

```bash
curl -L https://swiftlang.github.io/swiftly/swiftly-install.sh | bash
swiftly install latest
swift --version
```

Build and install:

```bash
npm run setup:linux

# or directly
swift build -c release --product portpilot
swift build -c release --product portpilot-tui
sudo cp .build/release/portpilot .build/release/portpilot-tui /usr/local/bin/
```

### Experimental source path (Windows: CLI, not validated)

Native Windows support has not been validated; do not assume macOS security parity. The experimental path requires [Swift for Windows](https://www.swift.org/install/windows/):

```powershell
swift build -c release --product portpilot
```

The TUI requires a POSIX terminal. On Windows, use WSL or the CLI.

## Development

Run from the repo root.

```bash
swift test                                   # unit tests (parsers, cron math, blocklist, layout)
swift build                                  # debug build of CLI + TUI
swift build -c release --product portpilot
swift build -c release --product portpilot-tui

xcodegen generate                            # regenerate PortPilot.xcodeproj from project.yml
xcodebuild -project PortPilot.xcodeproj -scheme PortPilot \
    -configuration Release -derivedDataPath .build/xcode build
```

The [Developer ID test build](docs/NETWORK_CONTROLS.md#developer-id-test-build)
includes the optional macOS filter in the same `PortPilot.app` as the port and
process tools. It has a different bundle ID from the standard build. Keep a
backup before switching and check your settings. Enabling the filter requires
macOS approval. Follow the [operator-assisted loopback checks](docs/NETWORK_CONTROLS.md#operator-assisted-loopback-checks)
on an isolated test Mac.
The Swift tests use an anonymous XPC connection. Only the operator checks
exercise macOS flow delivery and enforcement.

The Xcode scheme for the CLI target is `PortPilotCLI`, not `portpilot` — the two scheme names collide on case-insensitive filesystems (see CHANGELOG 3.1.0).

CI (`.github/workflows/build.yml`) runs `swift test` on macOS and Linux and builds internal validation binaries. The macOS job also [compiles the combined app and firewall provider](docs/NETWORK_CONTROLS.md#local-checks) without signing. It runs the native menu bar fixture when a desktop session is available and only compiles it on headless runners. Live firewall checks require a signed installation and operator approval. CI publishes nothing. The operator publishes release assets, npm and the Homebrew cask from signed `main` and a signed tag.

### npm scripts

| Script | Effect |
|--------|--------|
| `npm run build` | Build the macOS app (Release, via xcodegen + xcodebuild) |
| `npm run build:debug` | Debug app build |
| `npm run build:cli` / `build:tui` | `swift build -c release` for each product |
| `npm run build:all` | App + CLI + TUI |
| `npm run build:all:linux` | CLI + TUI |
| `npm run setup:linux` | Build CLI + TUI and install to `/usr/local/bin` (uses sudo) |
| `npm run install:app` / `install:cli` / `install:tui` | Copy built artifacts to `/Applications` / `/usr/local/bin` |
| `npm run release` | `build:all` plus install of app, CLI, and TUI |
| `npm run dev` | Debug app build and open it |
| `npm run uninstall` | Remove `/Applications/PortPilot.app` and the two binaries |
| `npm run clean` | Remove `.build` |

### Repository layout

```
Sources/
├── PortPilot/        # macOS menu bar app (SwiftUI + AppKit)
├── TerminalTUI/      # zero-dependency TUI engine (library)
├── PortPilotTUI/     # terminal UI app built on TerminalTUI
├── PortManagerLib/   # shared port/socket/connection/cronjob discovery, classification, proxy
└── PortKillerCLI/    # CLI (swift-argument-parser)
Tests/PortPilotTests/ # unit tests; no shelling out to lsof/ps, no tty
scripts/              # dev-install.sh, create_release.sh, release_signed_macos.sh, generate_sparkle_key.sh
project.yml           # xcodegen spec for PortPilot.xcodeproj
Package.swift         # SwiftPM manifest (CLI, TUI, TerminalTUI, PortManagerLib)
```

File-level tree and tech stack: [ARCHITECTURE.md](ARCHITECTURE.md).

## CLI reference

```bash
portpilot                                  # list (default subcommand)
portpilot list --start 3000 --end 9999     # port range
portpilot list --proto tcp --json          # protocol filter, JSON output
portpilot kill 5173                        # SIGTERM the process on the port
portpilot kill 5173 --force                # SIGKILL
portpilot kill :8080                       # colon prefix accepted
portpilot kill --timeout 3000 5173         # graceful-kill timeout in ms
portpilot pause 5173                       # SIGSTOP — socket stays bound, state kept
portpilot resume 5173                      # SIGCONT — resumes where it froze
portpilot pid 8080                         # print PID for a port
portpilot pids 3000 3001 3002              # PIDs for multiple ports
portpilot find --start 8000 --end 8999     # free ports in a range
portpilot kill-all                         # kill every listed process
portpilot connections                      # established connections, grouped by process
portpilot connections --suspect            # only processes with >50 connections
portpilot connections --blocklist          # only blocklisted remote hosts
portpilot connections --threats            # threat-engine assessment (same as Security Center)
portpilot connections --threats --json     # findings as JSON for scripts/agents
portpilot connections --watch 15           # headless auto-alert every 15s (Ctrl+C to stop)
portpilot connections --kill 12345         # kill by PID
portpilot connections --json
portpilot blocklist list                   # list blocklisted hosts
portpilot blocklist add 203.0.113.9        # flag an IP, domain, .suffix, or IPv4 CIDR
portpilot blocklist remove 203.0.113.9     # un-blocklist
portpilot cronjobs                         # user + system crontab entries
portpilot cronjobs --user-only             # personal crontab only
portpilot cronjobs --system-only           # /etc/crontab and /etc/cron.d only
portpilot cronjobs --json
portpilot launchd                          # scheduled launch agents, read-only
portpilot launchd --json
portpilot docker                           # Docker containers behind ports
portpilot program-pids --program node      # PIDs for a program name
portpilot program-kill --program node      # kill all PIDs for a program name
portpilot proxy --port 1080 --ssh user@host  # runs ssh -D 1080 -N user@host (SOCKS)
portpilot tui                              # launch portpilot-tui
portpilot interactive                      # basic interactive kill mode
```

`--json` output fields for `list`: `port`, `protocolName`, `pid`, `user`, `command`, `fullCommand`, `parentPID`, `startTime`, `workingDirectory`, `processPath`, `socketPath`, `cpuUsage`, `memoryMB`.

## TUI

```bash
portpilot-tui        # or: portpilot tui
```

Tabs: Ports, Sockets, Schedules, Connections. Blocklisted connections are marked in the Connections tab; press `!` there for a threats-only view (same engine as `connections --threats`).

| Key | Action |
|-----|--------|
| `↑↓` / `j` `k` | Navigate |
| `Enter` | Kill process (confirmation prompt) |
| `/` | Search / clear filter |
| `!` | Threats-only filter (Connections tab) |
| `Tab` | Switch tab |
| `i` | Process detail view (info + connections) |
| `r` | Refresh |
| `q` | Quit |

## Configuration

`~/.portpilot/blocklist.txt` — one entry per line: domain (with or without a leading `.`, matching the base name and subdomains), exact IPv4/IPv6 address, or IPv4 CIDR range. IPv6 CIDRs are not supported by this matcher. This list flags connections for detection; it does not block traffic. See the app's **Settings → Security FAQ**, [Security measures](docs/wiki/Security-Measures.md), or [mission.md](mission.md) for precautions.

```
upload.dev
52.45.119.88
192.168.1.0/24
2001:db8::1
.evil.com
```

Matching connections are flagged in `portpilot connections`, the TUI, and the menu bar app.

## Platform support

| Platform | App | Port discovery | Connections |
|----------|-----|----------------|-------------|
| macOS 13+ | Menu bar + window | `lsof` + `proc_pidpath` | `lsof` |
| Linux / WSL | - | `ss -tulnp` | `ss` |
| Windows (planned/partial, unvalidated) | - | `netstat -ano` + `tasklist /FO CSV` source path | `netstat` source path |

## Using TerminalTUI as a library

`TerminalTUI` is exported as a standalone SwiftPM library (no dependencies):

```swift
dependencies: [
    .package(url: "https://github.com/sriinnu/portpilot.git", from: "3.0.0"),
],
targets: [
    .executableTarget(
        name: "MyApp",
        dependencies: [.product(name: "TerminalTUI", package: "portpilot")]
    ),
]
```

```swift
import TerminalTUI

struct MyScreen: TUIScreen {
    mutating func render(into screen: inout Screen) {
        screen.put(row: 0, col: 0, text: "Hello", style: ANSI.bold + ANSI.fg(.cyan))
    }
    mutating func handleKey(_ key: KeyEvent) -> ScreenAction {
        switch key {
        case .char("q"): return .quit
        default: return .`continue`
        }
    }
}

let app = TUIApp(screen: MyScreen())
app.run()
```

## License

MIT — see [LICENSE](LICENSE).
