# Record and compare network activity on macOS

Use this when you want to know which ports and peers appeared during two
different tasks. A recording covers the sockets visible to your Mac account
during the recording window. A run name is a label you choose.

## Try it locally

1. Open **Network → Activity**. The waveform button in the main toolbar
   and **Timeline → Activity** open the same run library.
2. Enter a name such as `Baseline`, then click **Record**. Wait for a
   successful sample. Start your local development task and leave it running
   long enough to appear in the next sample.
3. Choose a process in **Map** to inspect its observed ports and peers.
   Search by short name, PID or endpoint. Drag the slider or use the arrow
   buttons to inspect earlier observations. **Latest** follows new samples.
4. **Changes** lists the first sample, differences and gaps. Select a row to
   open that sample. “Absent” means a previously seen relationship wasn't
   present in a later sample. This does not establish that the process exited.
5. Stop recording. Repeat under a different name, then open **Compare** and
   select the reference. Each side lists relationships observed only in
   that run, at any time during it. A reference must have finished.
6. **Save on Mac** keeps a finished run across launches. Use the trash
   button to remove a run. Unsaved runs disappear on quit.

The waveform button in the toolbar changes to a red recording indicator.
Closing the panel leaves sampling active. Reopen **Activity** to stop it.
Only one recording can run at a time in the app. It does not resume at launch.

## How to interpret a difference

PortPilot asks `lsof` for numeric TCP and UDP sockets in one pass as the
logged-in user. It waits 15 seconds after each attempt. A sample can miss
brief connections, sockets hidden by permissions and activity while the Mac
sleeps. The recording does not depend on the threat monitor or change its
learning, cooldowns or alert list. It can include unrelated background activity.

- The map groups a short process label and PID at a sample. A port is a TCP
  listener or a bound, unconnected UDP port. A peer is the other socket
  endpoint, including its port. The sample does not establish which side
  initiated the connection. Multiple sockets to the same endpoint under one
  process and protocol collapse into one relationship.
- Whole-run comparisons group by short label, transport, port or peer role,
  and endpoint. They ignore PIDs so a restart alone does not count as a
  change. Labels can coincide or be truncated. Remote ephemeral ports can
  differ across runs. Investigate differences before attributing them to a task.
- Timeouts, failed reads, unparseable records and truncated output leave a
  gap. A failed sample has no map. The next comparison uses the preceding
  successful sample. An empty successful sample can show zero links.
  A gap marker counts a missed attempt or an interval over 45 seconds
  between samples, at most once per sample. A run with no successful sample
  cannot be saved, compared or copied as a report.
- Recording ends at 2,880 samples (roughly 12 hours at the target interval),
  or before accepting a sample that would exceed 8,192 distinct observed
  links or 65,536 membership changes. Earlier samples remain available.
  The storage limits are independent of time. A busy Mac can fill a run sooner.

## Privacy and recovery

The app holds up to six temporary runs and six saved runs. Explicit saves
keep labels, PIDs, addresses, ports, protocols, times, changes and any IDs
you link in
`~/.portpilot/activity-runs.json`, up to 12 MiB across saved runs. Writes use
an advisory lock, private temporary file and atomic replacement. The app
directory uses mode 0700 and the history file 0600. These permissions do
not encrypt the contents or prevent reads by software running as you.
Avoid sensitive run names. No request bodies, headers, arguments, working
directories or environment values are part of this recorder.

A full archive refuses a new save. Remove a saved run you no longer need
and retry. PortPilot rejects invalid indexes, an unsupported version,
a symlink at the file or a file with group or other permissions. Quit the
app, keep a private backup and check ownership and file permissions before
restoring a known-good copy. To start over, move the invalid file aside
while the app is closed. The app does not silently reset unreadable history.
Deleting a run does not erase backups, clipboard contents or reports
already shared with another tool.

## Read the aggregate report

```sh
portpilot activity
portpilot activity --run "$RUN_ID"
portpilot activity --run "$RUN_ID" --compare "$REFERENCE_ID"
```

The first command lists saved summaries in save order, newest first. Get the
IDs from `runs[].runId` or right-click a saved run in the app to copy its command.
**Copy summary** also works for finished temporary runs. It writes JSON to the
system clipboard. In **Compare**, the copy includes both runs. Search and
slider position do not limit the report. The CLI has no access to unsaved runs.

The [JSON schema](contracts/portpilot.activity.v1.schema.json) describes
`portpilot.activity.v1`. Validate the schema and scope before consuming a
report. Only successful commands produce usable JSON. An empty list means no
runs were saved. Reading failed if the command exits nonzero.

| Field | Meaning |
| --- | --- |
| `scope` | `visible_mac_sockets` covers the account's visible sockets across the Mac. |
| `runId` | A PortPilot recording UUID. It carries no authority to open, pause or terminate a process. |
| `startedAt`, `endedAt` | Recording boundaries in UTC. Sampling is intermittent within that window. |
| `stopReason` | `stopped` for a manual stop or `capacity` when a limit ended recording. |
| `successfulSamples`, `missedSamples`, `gaps` | Coverage indicators. Missed attempts are included in gaps. |
| `processLabels` | Distinct short process names observed across the whole run. |
| `portRelations`, `peerRelations` | Unique relationships under the comparison rules above. |
| `comparison` | Present only for an explicit comparison. `onlyInRun` refers to `runs[0]` and `onlyInReference` to `runs[1]`. |

## Link a session to a saved run

1. Select the recording and choose **Save on Mac → Session**. For Lakshmana
   Rekha use the managed session UUID. For Chitragupta use both the task ID
   and lane ID from the same execution.
2. Type the IDs, click **Paste IDs**, or choose **Use IDs from…** to reuse a
   previous run's IDs. Review the fields and click **Link session**. No app
   is contacted. Only this recording changes.
3. Open another recording with the same IDs and choose **Session → Compare**
   beside the first run. This compares the two complete Mac-wide observation
   windows. It does not filter to the session's sockets.
4. **Unlink** removes the IDs while keeping the recording. Unlink before
   changing IDs. If a second window changed the run first, reopen Activity
   and check its saved state before trying again.

**Paste IDs** reads clipboard text only when pressed. It accepts a nonzero
session UUID, or up to 4,096 UTF-8 bytes containing Chitragupta identity JSON.
Both of these examples fill the same fields.

```json
{"taskId":"task-checkout-42","laneId":"lane-build-3"}
```

```json
{"task":{"id":"task-checkout-42"},"lane":{"id":"lane-build-3"}}
```

The second form may be under `execution` in a resolved identity. If the
outer object includes aliases, both must match. Only the two IDs are saved.
Use 1–128 ASCII characters per ID, starting with a letter or digit. The
remaining characters may also include dots, underscores, colons and hyphens.
Don't paste prompts, transcripts, credentials or other application data.

The archive uses version 2 while any saved recording has a link. Older
PortPilot builds will refuse that file. Unlink all recordings using the
newer build to return to version 1. Keep a private backup before downgrading.

## Export one linked report

**Copy summary**, ordinary CLI reports and comparisons omit all session IDs.
To include the IDs, choose **Session → Copy linked report** or right-click
the run and choose **Copy CLI command for linked report**.

```sh
portpilot activity --run "$RUN_ID" --linked
```

This read-only command fails without a saved, linked run or with `--compare`.
The [linked report schema](contracts/portpilot.activity.link.v1.schema.json)
uses the local aggregate schema beside it. Validate both with JSON Schema
2020-12. The envelope contains the following fields.

| Field | Meaning |
| --- | --- |
| `schema` | `portpilot.activity.link.v1` |
| `association` | `user_supplied`. Neither application has verified it. |
| `context` | Exactly one of `lakshmanaRekha.sessionId` or the pair `chitragupta.taskId` and `chitragupta.laneId`. |
| `report` | An ordinary `portpilot.activity.v1` report with exactly one run. Its ID is `report.runs[0].runId`. |

Treat IDs as private input. Reports can reveal work times and activity levels.
No process names, PIDs, peer addresses, run names or request details are added
from the recording. Previously shared copies survive unlinking or deletion.
The listener MCP grant has no access to this archive. Never grant permissions
or apply policy based on a link. No daemon sync or automatic export runs.
