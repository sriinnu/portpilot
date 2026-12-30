# HTTP and HTTPS inspection in PortPilot

## What works in this source tree

The macOS app and shared Swift library can read incoming HTTP/1 directly
from an opted-in development server or observe an explicit Quick Proxy route.
The engine runs in the app, without ProxyPin or a separate daemon. The
[network MCP tool](NETWORK_CONTROLS.md) can read aggregate counts for one
shared listener. It has no access to HTTP fields. The CLI's existing `proxy`
command remains OpenSSH SOCKS.

## Direct server inspection

Click the **Requests** icon on a TCP row, choose **View requests** from
the row menu, or click **Requests** next to the selected process. The app
looks for the selected process's local development feed. If none is
available it can open an existing Quick Proxy inspection for that port.
Proxy history describes the route and can span several process lifetimes.
A process that cannot be verified must be selected again after a refresh.

### One-time Node development setup

Use the bundled helper only with a server and test data you control. The
**Requests** panel shows the helper path for your running copy of PortPilot.
For example, if the new build is in Applications, change the creation of
your own `node:https` server as follows. Keep the existing `tlsOptions`,
request handler and `server.listen` call.

```js
const https = require('node:https')
const devServer = require('/Applications/PortPilot.app/Contents/Resources/portpilot-dev.cjs')
const server = devServer(https, tlsOptions, handler)
server.listen(3000, '127.0.0.1')
```

For plain HTTP, use `devServer(require('node:http'), {}, handler)`.
Use the helper in development code only. Start the server with
`NODE_ENV=development` and an explicit `127.0.0.1` or `::1` bind. The helper
uses Node's [custom message and response classes](https://nodejs.org/api/http.html#httpcreateserveroptions-requestlistener)
and expects a conventional HTTP/1 handler. Use ordinary Node server options
without custom message classes. No npm install is needed.

1. Select the new listener and click **Requests**. Keep the view open.
2. Use your existing client and URL. The server still handles its own TLS
   and certificates. No new trust settings or HTTP proxy are involved.
3. Open **Details** for a completed response. The lock indicates HTTPS.
   The handshake, route, application headers and body prefixes come from
   the server. Timing measures server dispatch to writing response headers.
4. Close the direct view to detach and discard this history. If the process
   restarts, select its new row. Remove the helper call and restart the
   service to turn off its feed altogether.

**Privacy.** The helper offers one read-only Unix socket under
`/tmp/portpilot-dev-<uid>`, a directory owned by the account with mode 0700.
Other processes in the **same account** can also subscribe while the helper
is enabled. There is no app signature check on the Node side. The adapter
and Swift reader mask common header and query credentials independently.
Paths, bodies and unrecognized fields can still contain secrets. Use
synthetic data. No request file is created.

**Coverage.** A subscription starts with new incoming requests, including
those on a reused connection. A completed response produces a report.
Earlier requests, client-side outbound calls, automatically generated wire
headers, trailers, upgrades and HTTP/2 or HTTP/3 are outside this source.
Streaming responses appear only when finished. An early reply can leave
the request body incomplete. The adapter observes at most eight exchanges
concurrently. Slow readers, interruptions and oversized reports can cause
gaps. Gap indicators are warnings, not exact counts of dropped transactions.
Both sources share a 200-row history with a 1 MiB prefix per body and a
16 MiB session budget for bodies.

### What a daemon can see

A port identifies a listener in a snapshot. A process can own multiple
listeners and act as a client. A connection can carry multiple HTTP
exchanges. A per-user daemon could keep a timeline of process incarnations,
connections and explicit subscriptions. An approved
[transparent proxy extension](https://developer.apple.com/documentation/networkextension/netransparentproxyprovider)
can handle matching new flows. Neither supplies HTTP messages hidden by
[TLS](https://www.rfc-editor.org/rfc/rfc8446.html#section-1).
For outgoing HTTPS, the app would need to share its own transactions.
There is no way here to recover unrecorded traffic after the fact. The
[HTTP Traffic instrument](https://developer.apple.com/documentation/foundation/analyzing-http-traffic-with-instruments)
can store plaintext in traces and system logs. PortPilot does not use it.

## Quick Proxy

Open **Overview → Quick Proxy → Inspect HTTP** on a local TCP service.
Choose an unused loopback port, select a transport and capture mode, then
start inspection. Send your development client to the new address.
**Requests** displays only traffic through this relay. The connection
button isolates requests sharing an observed TCP pair.
The short label stands for a random ID, while filtering uses the full ID.
The connection summary counts TCP pairs with retained HTTP requests, even
if their sockets have since closed. It shows how many saw a 4xx or 5xx.
Select one to see its median, slowest response, pending and incomplete counts.

Press **⌘F** to search by method, captured path or status. Tab to the list
and use the arrow keys to select a request. **⌘T** toggles the selected
TCP connection filter. In Full details, **⌘I** opens the selected exchange
and **⌘[** goes back. **⇧⌘R** resets the search, Errors only and TCP filters
together. The filtered count covers requests. Listener events are separate.

**Close** keeps the proxy and capture running. **Stop inspection…** asks
before closing that proxy, disconnecting its clients and discarding history.

### Choose what to capture

| Mode | What you can read |
|---|---|
| Summary (default) | Method, response status, time to headers and a temporary connection ID |
| Summary + paths | Summary plus a short path without query, fragment or semicolon parameters |
| Full details | Summary, request and status lines, header fields in order, interim responses, trailers and body bytes |

Use **Full details** only with development data you control. Open **Requests**,
filter by method, summary path or status, then choose **Details**. Request and
response appear side by side. The header and body areas resize independently.
HTTPS details show the negotiated TLS version, cipher suite and available
application protocol for each TLS connection. The service hop can be plaintext.
Select **Text**, **JSON** or **Hex** when available. Formatting JSON can change
key order, duplicate keys and number formatting. Text preserves the decoded
UTF-8 representation. HTML and URLs display as inert text.

The local history masks recognized credentials in header names such as
Authorization, Cookie, Set-Cookie and X-API-Key and in common query fields.
The forwarded bytes are unchanged. Masking is heuristic. Request bodies,
responses, paths, custom fields and query strings can still contain secrets.
Any local client that can reach the listener can send data through it.
Keep authentication on the service. Avoid live credentials and production data.
Stopping and clearing cannot retract data already read or copied.

The cap is **1 MiB per body** and **16 MiB of retained body bytes per
session**. A truncated prefix includes the byte count observed so far.
Older message details can expire before their summaries. Hex shows captured
entity bytes in 4 KiB pages. For a complete gzip, deflate or Brotli body,
PortPilot can decode up to 2 MiB on demand. Hex then shows the decoded bytes.
Unsupported, incomplete or oversized encodings remain available as captured
bytes. Pretty JSON is offered for complete objects and arrays up to 64 KiB,
32 levels of nesting and 2 MiB of formatted output.

### Connect a test client

| Client → service | Use when |
|---|---|
| HTTP → HTTP | Both the client and the local service speak plaintext HTTP/1 |
| HTTPS → HTTP | The test client needs HTTPS while your development service speaks HTTP on loopback |
| HTTPS → HTTPS | The local service also expects TLS and serves a certificate for `localhost` |

For example, select a local HTTP server on port 3000, listen on 9001,
choose **HTTPS → HTTP** and **Full details**, then **Start inspection**.
Choose **Save public certificate…**. This saves only the public certificate
of PortPilot's temporary HTTPS server. From the directory containing the
saved PEM, use the displayed command with your test path. Here is a request
for an owned test endpoint that accepts JSON.

```sh
curl -q --noproxy '*' --http1.1 --cacert PortPilot-9001.pem \
  -H 'Content-Type: application/json' --data '{"quantity":2}' \
  https://127.0.0.1:9001/orders
```

The listener creates a fresh, self-signed P-256 server leaf for each session.
It covers only `localhost` and `127.0.0.1`. The private key stays in memory.
The public certificate expires after 24 hours. Save a new PEM after each
restart and remove old public files when finished. Scope trust to this client
and session. Keep verification on. PortPilot never installs a CA, changes
system trust, changes system proxy settings or reads unrelated TLS sessions.
The local listener is server-authenticated only. It does not authenticate
the identity of clients that connect.

With **HTTPS → HTTPS**, the second TLS connection dials `127.0.0.1` and
validates `localhost` using platform trust. For a self-signed development
service, use **Choose service PEM…** before starting. Select only that
service's public leaf certificate, up to 32 KiB. PortPilot requires the
exact certificate and applies the localhost TLS server policy for the session.
The listener PEM and service PEM serve different connections. A rejected
service certificate ends the connection without forwarding the HTTP request.
The handshake uses [Apple Network TLS options](https://developer.apple.com/documentation/network/nwprotocoltls/options)
with an [in-memory local identity](https://developer.apple.com/documentation/security/sec_protocol_options_set_local_identity%28_%3A_%3A%29)
and, for the explicit service certificate, [scoped trust anchors](https://developer.apple.com/documentation/security/sectrustsetanchorcertificates%28_%3A_%3A%29).

### Reading the evidence

- Time starts with the first observed byte of a request and ends with the
  final response headers. This includes request upload time and can include
  target connection setup. It excludes time spent downloading the response
  body. A returned status cannot establish that the whole response arrived.
- Pending means the decoder has seen a request head and is waiting for final
  headers. Incomplete means inspection ended before they arrived. A gap
  reports a decoder stop or failure to establish an HTTPS connection.
  The detail view tracks each body's completion independently. A completed
  response header can coexist with an incomplete response body.
- **Errors only** includes interrupted requests and HTTP 400–599. The
  before/after comparison uses only responses with observed final headers.
  It shows errors, response counts and median header time for all retained
  requests grouped by start time, independent of list filters.
- The comparison appears when both sides of the latest observed TCP bind on
  the target port have samples. Changes are sampled from the app's bounded
  activity log. A PID belongs to a listener observation. Port reuse, multiple
  listeners, polling delay, clock changes, connection reuse and different
  request mixes all limit attribution. Compare like workloads before drawing
  conclusions. A time match cannot authorize a process action.
- History is per session, in memory, capped at 200 entries. Clearing removes
  request records. Decoder stop counts remain for the lifetime of the proxy,
  since clearing the list cannot restart an opaque stream. Pending responses
  cannot recreate cleared entries. Closing the sheet keeps the proxy
  running. Stopping closes connections and drops the session.

### Recovery

If startup fails, check whether another service owns the chosen port and
select a different unused one. If the view stays empty, verify the client is
using the new port and the target accepts connections on `127.0.0.1`. A service
bound only to IPv6 cannot be reached this way. Some applications check Host,
Origin or redirect URLs. PortPilot forwards those unchanged. A redirect can
take the next request outside the relay. Keep target authentication enabled.
Switch the client back to its original address before stopping the proxy.
For client HTTPS failures check the URL, port, HTTP/1.1 support and current
session PEM. For target HTTPS failures check the selected service protocol,
the certificate's validity for localhost and the selected service PEM.
If you see likely TLS on a plain listener, choose the correct HTTPS transport
and restart. A protocol upgrade stops HTTP decoding for that pair.

## Core contract

1. `TCPProxyManager` only enables inspection for a fixed `127.0.0.1` target,
   loopback listener, different valid ports and at most 64 clients. No URL,
   Host header or script can pick a new upstream. It enqueues unchanged
   bytes, then feeds the observer on the serial relay queue.
2. `HTTP1Observer` maintains independent state per direction and one FIFO of
   at most 16 pending requests per TCP pair. It recognizes common HTTP/1.0
   and 1.1 origin-form requests and OPTIONS *, tracks fixed-length and chunked
   bodies, handles interim responses, HEAD, 204, 304 and close-delimited
   responses, and stops on a protocol upgrade. It follows a conservative
   subset of [RFC 9112](https://www.rfc-editor.org/rfc/rfc9112.html#section-6).
   Each direction has an 8 KiB line limit and 16 KiB header or trailer limit.
   Chunk-size lines are bounded. Conflicting lengths, unsupported coding,
   unrecognized protocol or framing errors stop inspection for that pair.
   In detail mode there are at most 256 fields per block and four retained
   interim responses per request. A TLS-like first byte on a plain connection
   is a hint. The decoder never scans payload bytes for a new request.
3. `HTTPInspectionBuffer` retains method, request time, status, delay and
   ephemeral request and connection IDs. Full details are stored separately
   by request ID. Parsing needs transient header bytes. Summary paths stop at the first
   query, fragment or semicolon delimiter and are clipped to 160 characters.
   No request data enters the activity log, threat baseline or persistent
   settings. `HTTPInspectionReader` reads one session, hides paths by default,
   and returns no snapshot after stop. Its API has no proxy or process controls.
   It is a code boundary, not authentication for another process.
4. The macOS sheet reads twice per second. For Quick Proxy it overlays TCP listener events
   without writing HTTP details into the shared activity log. The relay and
   decoder work with the sheet closed.
5. `ServiceHTTPSource` uses a nonblocking local socket. It checks the peer
   UID, PID and selected process's kernel incarnation before accepting data
   and rechecks the incarnation during reads. The sender reports the port
   and all HTTP fields. These are app claims, never packet evidence. Each
   JSON line is bounded to 3 MiB. A malformed record counts as a gap.
   An oversized line ends the subscription. A remote disconnect keeps
   history in the open sheet. Closing the sheet revokes readers.

The current build cannot transparently follow every connection owned by a
process. It does not interpret opaque TLS, HTTP/2, HTTP/3, WebSocket frames,
gRPC or arbitrary database protocols. It does not modify requests.

## Product direction

The goal is to answer **what changed across my local services, and how can
I reproduce it?** One PortPilot install should cover capture, investigation,
reproduction and automation. Keep the native Swift engine usable without
any background service or agent. The items below are proposals.

| Capability | Native direction | Acceptance before enabling |
|---|---|---|
| Inspect | Form and multipart views, body search, domain filters, favorites and HAR import/export | Per-session detail consent, strict byte and time limits, redaction before export, private storage only on explicit save |
| Protocols | HTTP/2 streams, WebSocket frames, SSE, gRPC, GraphQL operations and MQTT topics | Maintained codecs, independent stream accounting, explicit gaps for unavailable or partial data |
| HTTPS | Add instrumentation in applications the developer controls alongside explicit TLS endpoints | Visible scope and trust lifecycle, normal certificate validation, no silent changes to system trust |
| Reproduce | Request composer, copy as code, fixture generation, replay, local response mapping, breakpoints, delays, throttling, failure simulation and request/response rules | Preview exact effects, default to disposable local fixtures, fresh authorization for outbound sends, no automatic retries of writes |
| Extend | Declarative rules before scripts, conversion tools, project-specific decoders and reusable test recipes | Bounded execution, isolated extensions, explicit data and network permissions, no execution of code from captures |
| Devices | Pair a developer-owned device, group by device and project, synchronize selected profiles | Authenticated encrypted sessions, expiry and revocation, no wildcard listener by default |
| Compare | Align listener, CPU, memory, process and request timelines with project and revision metadata | Show provenance and missing intervals. Separate observed links from guesses |
| Regression testing | Compare the same route across builds, flag new error clusters, changed schemas, repeated retries, fan-out and slow startup | Require adequate comparable samples. Generate a sanitized local test fixture for review |

ProxyPin's [feature list](https://github.com/wanghongenpin/proxypin/tree/v1.4.2)
and [MCP tools](https://github.com/wanghongenpin/proxypin/blob/v1.4.2/SKILL.md)
are comparison points. Native development does not require bundling its Flutter
runtime or controlling its app.

## Future daemon and inspection tools

Move session ownership to a bundled, optional, per-user service when inspection
must survive closing the app or support multiple clients. Keep the same
engine, one owner per relay, a visible running indicator, an explicit stop,
bounded leases and no silent restart of capture. Use authenticated local IPC
with peer validation. No public admin port. The app, CLI and TUI can then
subscribe to the same session without copying or double-counting traffic.

The current stdio adapter reports a single listener summary. Extending this
to individual requests or comparing windows needs additional grants.
A useful question for a future tool is
“Which requests got slower after the last bind, and were they all on one
connection?” Return timestamps, denominators, missing observations and short
evidence references. Render attacker-controlled text as data. No content
from a request can authorize a tool call.

Keep capture authority, read authority and mutation authority separate. A
local UI choice to show a path grants nothing to an agent. The agent may
send tool output to a remote model. Require a separate, revocable grant for
each sensitive field class, a short lifetime, a response budget and local
audit records without traffic contents. A revoked or expired grant must fail
on the next read. Never grant process signals, certificate changes, replay
or proxy reconfiguration through the summary reader.

## Local verification

Use the cached dependencies described in [AGENTS.md](../AGENTS.md). Run
`swift test --disable-automatic-resolution --skip-update --filter 'HTTP|ProxyIntegrationTests'`.
The tests use synthetic messages and disposable IPv4 loopback fixtures.
They cover fragmented headers and chunks, pipelining, byte preservation,
reader scope, ambiguity, limits, lifecycle, time comparisons and opaque
forwarding. On macOS curl exercises the session PEM, different identities,
both TLS legs and negative trust cases on loopback. `ServiceHTTPTests` also
uses a disposable Node HTTPS server when Node is already installed in
`/opt/homebrew/bin` or `/usr/local/bin`. It verifies the original client
before, during and after a subscription, including a large upload and reply,
masking, stale identity and a wrong-PID peer. A build does not verify
installed-app behavior. Manual acceptance
should inspect one owned test service, change its listener while observing
requests, verify filter and clear behavior, then restore the client and stop
the relay. Do not start a copy with restored Guard settings as a test.
